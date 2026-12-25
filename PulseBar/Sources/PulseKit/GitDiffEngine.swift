import Darwin
import Foundation
import os

// MARK: - Async Non-Blocking Process Runner (Zero Thread.detachNewThread)

package struct ProcessOutput: Sendable {
    package var status: Int32
    package var stdout: Data
    package var stderr: Data
    package var timedOut: Bool

    package var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }
}

package enum AsyncProcess {
    /// Runs an executable asynchronously using non-blocking Pipe readability handlers and a DispatchSourceTimer.
    /// Zero raw OS threads spawned per process.
    package static func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        timeoutSeconds: Double = 4.0,
        maxOutputBytes: Int = 512 * 1024
    ) async -> ProcessOutput {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            if let currentDirectoryURL {
                process.currentDirectoryURL = currentDirectoryURL
            }
            if let environment {
                process.environment = environment
            }

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            process.standardInput = FileHandle.nullDevice

            final class RunnerState: @unchecked Sendable {
                let lock = OSAllocatedUnfairLock()
                let process: Process
                let outPipe: Pipe
                let errPipe: Pipe
                let maxOutputBytes: Int
                let continuation: CheckedContinuation<ProcessOutput, Never>
                var outData = Data()
                var errData = Data()
                var finished = false
                var timedOut = false
                var timer: DispatchSourceTimer?

                init(
                    process: Process,
                    outPipe: Pipe,
                    errPipe: Pipe,
                    maxOutputBytes: Int,
                    continuation: CheckedContinuation<ProcessOutput, Never>
                ) {
                    self.process = process
                    self.outPipe = outPipe
                    self.errPipe = errPipe
                    self.maxOutputBytes = maxOutputBytes
                    self.continuation = continuation
                }

                func complete(status: Int32) {
                    let result: ProcessOutput? = lock.withLock {
                        guard !finished else { return nil }
                        finished = true
                        timer?.cancel()
                        timer = nil
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        errPipe.fileHandleForReading.readabilityHandler = nil
                        if let tailOut = try? outPipe.fileHandleForReading.readToEnd(),
                           !tailOut.isEmpty,
                           outData.count < maxOutputBytes
                        {
                            outData.append(tailOut.prefix(maxOutputBytes - outData.count))
                        }
                        return ProcessOutput(
                            status: status,
                            stdout: outData,
                            stderr: errData,
                            timedOut: timedOut
                        )
                    }
                    if let result {
                        continuation.resume(returning: result)
                    }
                }

                func handleTimeout() {
                    let shouldKill = lock.withLock { () -> Bool in
                        guard !finished else { return false }
                        timedOut = true
                        return true
                    }
                    if shouldKill && process.isRunning {
                        process.terminate()
                    }
                }
            }

            let state = RunnerState(
                process: process,
                outPipe: outPipe,
                errPipe: errPipe,
                maxOutputBytes: maxOutputBytes,
                continuation: continuation
            )

            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                state.lock.withLock {
                    if state.outData.count < state.maxOutputBytes {
                        let room = state.maxOutputBytes - state.outData.count
                        state.outData.append(chunk.prefix(room))
                    }
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                state.lock.withLock {
                    if state.errData.count < 64 * 1024 {
                        state.errData.append(chunk.prefix(64 * 1024 - state.errData.count))
                    }
                }
            }

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                state.handleTimeout()
            }
            state.lock.withLock { state.timer = timer }
            timer.resume()

            process.terminationHandler = { proc in
                state.complete(status: proc.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                state.complete(status: -1)
            }
        }
    }
}

// MARK: - Turn-Start Git Baseline & Safe Diff Engine

package struct FileFingerprint: Equatable, Hashable, Sendable {
    package var status: String
    package var mtimeNs: Int64
    package var size: Int64
}

package struct GitBaseline: Equatable, Sendable {
    package var repoRoot: String
    package var branch: String?
    package var headSHA: String?
    package var dirtyFiles: [String: FileFingerprint]
    package var capturedAtMs: Int64
}

/// Strictly read-only, sandbox-hardened Git diff engine.
/// Uses Turn-Start baseline capture -> 2-3 fast `git` calls per turn (zero English reflog regex,
/// zero deleted-file-to-`/` mtime walk, zero live-tree drift when viewing diffs).
package enum GitDiffEngine {
    package static let maxPatchBytes = 256 * 1024

    /// Fast, zero-subprocess `.git/HEAD` branch reader for live running rows.
    package static func quickBranch(cwd: String) -> String? {
        guard !cwd.isEmpty else { return nil }
        var current = URL(fileURLWithPath: cwd).standardizedFileURL
        for _ in 0..<12 {
            let dotGit = current.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                let headURL: URL
                if isDir.boolValue {
                    headURL = dotGit.appendingPathComponent("HEAD")
                } else if let text = try? String(contentsOf: dotGit, encoding: .utf8),
                          text.hasPrefix("gitdir:")
                {
                    let raw = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolved = raw.hasPrefix("/")
                        ? URL(fileURLWithPath: raw)
                        : current.appendingPathComponent(raw).standardizedFileURL
                    headURL = resolved.appendingPathComponent("HEAD")
                } else {
                    return nil
                }
                guard let head = try? String(contentsOf: headURL, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                else { return nil }
                if head.hasPrefix("ref: refs/heads/") {
                    return String(head.dropFirst("ref: refs/heads/".count))
                }
                if head.count >= 7 {
                    return String(head.prefix(7))
                }
                return nil
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    /// Resolves a real git binary (never triggering macOS CLT install stub at /usr/bin/git).
    package static func resolveGitBinary() -> URL? {
        let candidates = [
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/usr/bin/git",
        ]
        for path in candidates {
            if path == "/usr/bin/git" {
                // Only use /usr/bin/git if CLT or Xcode is actually installed (avoid GUI stub prompt).
                let hasCLT = FileManager.default.isExecutableFile(atPath: "/Library/Developer/CommandLineTools/usr/bin/git")
                    || FileManager.default.isExecutableFile(atPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/git")
                if !hasCLT { continue }
            }
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// Captures a lightweight read-only baseline at turn start (2 fast calls, ~15ms).
    package static func captureBaseline(cwd: String, nowMs: Int64) async -> GitBaseline? {
        guard !cwd.isEmpty, let git = resolveGitBinary() else { return nil }
        let rev = await runSafeGit(
            git,
            in: cwd,
            args: ["rev-parse", "--show-toplevel", "HEAD"]
        )
        // Handle unborn repo (no HEAD yet) gracefully.
        let root: String
        var headSHA: String?
        if rev.status == 0 {
            let lines = rev.stdoutString.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let first = lines.first, !first.isEmpty else { return nil }
            root = SessionKey.normalizePath(first)
            if lines.count >= 2 && lines[1].count >= 7 {
                headSHA = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            let rootOnly = await runSafeGit(git, in: cwd, args: ["rev-parse", "--show-toplevel"])
            guard rootOnly.status == 0 else { return nil }
            root = SessionKey.normalizePath(rootOnly.stdoutString)
            guard !root.isEmpty else { return nil }
        }
        let branch = quickBranch(cwd: root)

        let dirty = await readDirtyFingerprints(git: git, repoRoot: root)
        return GitBaseline(
            repoRoot: root,
            branch: branch,
            headSHA: headSHA,
            dirtyFiles: dirty,
            capturedAtMs: nowMs
        )
    }

    /// Measures exact turn changes (commits + working tree edits) with zero live-tree drift.
    package static func measureTurn(
        cwd: String,
        baseline: GitBaseline?,
        sharedWith: [String] = [],
        nowMs: Int64
    ) async -> TurnDiff? {
        guard !cwd.isEmpty, let git = resolveGitBinary() else { return nil }

        // Resolve current repo root, branch, and HEAD.
        let endBaseline = await captureBaseline(cwd: cwd, nowMs: nowMs)
        guard let end = endBaseline else { return nil }
        let root = end.repoRoot

        // 1. Identify commits made during this turn (locale-independent rev-list).
        var commitCount = 0
        var baseCommitForDiff: String? = baseline?.headSHA
        if let startSHA = baseline?.headSHA, let endSHA = end.headSHA, startSHA != endSHA {
            let revList = await runSafeGit(git, in: root, args: ["rev-list", "--count", "\(startSHA)..\(endSHA)"])
            if revList.status == 0, let count = Int(revList.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) {
                commitCount = count
            }
            if commitCount == 0 {
                // Rebase / amend moved HEAD off startSHA: use merge-base or parent.
                let mb = await runSafeGit(git, in: root, args: ["merge-base", startSHA, endSHA])
                if mb.status == 0 {
                    let mbSHA = mb.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !mbSHA.isEmpty && mbSHA != endSHA {
                        baseCommitForDiff = mbSHA
                        let recount = await runSafeGit(git, in: root, args: ["rev-list", "--count", "\(mbSHA)..\(endSHA)"])
                        commitCount = Int(recount.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
                    }
                }
            }
        }

        // 2. Identify working-tree files modified during this turn by comparing against baseline fingerprints.
        var changedDirtyPaths: Set<String> = []
        if let baseline, baseline.repoRoot == root {
            for (path, fp) in end.dirtyFiles {
                if baseline.dirtyFiles[path] != fp {
                    changedDirtyPaths.insert(path)
                }
            }
        } else {
            // No baseline (e.g. turn started before Pulse launched): report current dirty set.
            changedDirtyPaths = Set(end.dirtyFiles.keys)
        }

        // 3. Collect committed files + numstat + unified patch in a single diff pass.
        var committedPaths: Set<String> = []
        var fileMap: [String: DiffFile] = [:]
        var patchChunks: [String] = []
        var patchBytes = 0
        var truncated = false

        if commitCount > 0, let fromSHA = baseCommitForDiff, let toSHA = end.headSHA {
            let commitStat = await runSafeGit(git, in: root, args: ["diff", "--no-ext-diff", "--no-textconv", "--numstat", fromSHA, toSHA])
            if commitStat.status == 0 {
                for df in parseNumstat(commitStat.stdoutString) {
                    committedPaths.insert(df.path)
                    fileMap[df.path] = df
                }
            }
            let commitPatch = await runSafeGit(
                git,
                in: root,
                args: ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--unified=3", fromSHA, toSHA],
                maxBytes: maxPatchBytes
            )
            if commitPatch.status == 0 && !commitPatch.stdoutString.isEmpty {
                appendPatch(commitPatch.stdoutString, to: &patchChunks, bytes: &patchBytes, truncated: &truncated)
            }
        }

        // 4. Collect working-tree diff for tracked changed paths + untracked new files.
        let trackedDirty = changedDirtyPaths.filter { end.dirtyFiles[$0]?.status != "?" }.sorted()
        let untrackedDirty = changedDirtyPaths.filter { end.dirtyFiles[$0]?.status == "?" }.sorted()

        if !trackedDirty.isEmpty {
            let headRef = end.headSHA ?? "4b825dc642cb6eb9a060e54bf8d69288fbee4904" // empty tree SHA
            let statArgs = ["diff", "--no-ext-diff", "--no-textconv", "--numstat", headRef, "--"] + trackedDirty
            let workStat = await runSafeGit(git, in: root, args: statArgs)
            if workStat.status == 0 {
                for df in parseNumstat(workStat.stdoutString) {
                    var merged = df
                    merged.isDeleted = end.dirtyFiles[df.path]?.status.contains("D") ?? false
                    if let existing = fileMap[df.path] {
                        merged.additions += existing.additions
                        merged.deletions += existing.deletions
                        merged.isBinary = merged.isBinary || existing.isBinary
                    }
                    fileMap[df.path] = merged
                }
            }
            let patchArgs = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--unified=3", headRef, "--"] + trackedDirty
            let workPatch = await runSafeGit(git, in: root, args: patchArgs, maxBytes: maxPatchBytes)
            if workPatch.status == 0 && !workPatch.stdoutString.isEmpty {
                appendPatch(workPatch.stdoutString, to: &patchChunks, bytes: &patchBytes, truncated: &truncated)
            }
        }

        // Format untracked new files cleanly into DiffFile + synthetic unified diff.
        for relPath in untrackedDirty {
            let fullURL = URL(fileURLWithPath: root).appendingPathComponent(relPath)
            guard let data = try? Data(contentsOf: fullURL, options: .mappedIfSafe) else { continue }
            let isBinary = data.prefix(8192).contains(0)
            if isBinary {
                fileMap[relPath] = DiffFile(path: relPath, additions: 0, deletions: 0, isBinary: true, isUntracked: true)
                appendPatch("diff --git a/\(relPath) b/\(relPath)\nnew file\nBinary file \(relPath)\n", to: &patchChunks, bytes: &patchBytes, truncated: &truncated)
            } else {
                var text = String(data: data.prefix(64 * 1024), encoding: .utf8) ?? ""
                if text.hasSuffix("\n") { text.removeLast() }
                let lines = text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false)
                let lineCount = lines.count
                fileMap[relPath] = DiffFile(path: relPath, additions: lineCount, deletions: 0, isBinary: false, isUntracked: true)
                var synthetic = "diff --git a/\(relPath) b/\(relPath)\nnew file\n--- /dev/null\n+++ b/\(relPath)\n@@ -0,0 +1,\(lineCount) @@\n"
                for line in lines.prefix(400) {
                    synthetic += "+\(line)\n"
                }
                if lines.count > 400 {
                    synthetic += "... (\(lines.count - 400) more lines omitted)\n"
                }
                appendPatch(synthetic, to: &patchChunks, bytes: &patchBytes, truncated: &truncated)
            }
        }

        let sortedFiles = fileMap.values.sorted { $0.path < $1.path }
        let totalAdd = sortedFiles.reduce(0) { $0 + $1.additions }
        let totalDel = sortedFiles.reduce(0) { $0 + $1.deletions }

        let hasCommitted = commitCount > 0 && !committedPaths.isEmpty
        let hasUncommitted = !changedDirtyPaths.isEmpty
        let commitState: CommitState
        if hasCommitted && hasUncommitted {
            commitState = .mixed
        } else if hasCommitted {
            commitState = .committed
        } else if hasUncommitted {
            commitState = .uncommitted
        } else {
            commitState = .none
        }

        let summary = DiffSummary(
            fileCount: sortedFiles.count,
            additions: totalAdd,
            deletions: totalDel,
            commitState: commitState,
            commitCount: commitCount,
            sharedWith: sharedWith
        )

        return TurnDiff(
            repoRoot: root,
            branch: end.branch,
            summary: summary,
            files: sortedFiles,
            unifiedPatch: patchChunks.joined(separator: "\n"),
            truncated: truncated,
            capturedAtMs: nowMs
        )
    }

    // MARK: - Sandbox-Hardened Git Invocation

    private static func runSafeGit(
        _ git: URL,
        in cwd: String,
        args: [String],
        maxBytes: Int = 256 * 1024
    ) async -> ProcessOutput {
        // Defense against hostile repo-local .git/config written by sandboxed agents.
        let safePrefix = [
            "--no-optional-locks",
            "-c", "core.fsmonitor=false",
            "-c", "core.hooksPath=/dev/null",
            "-c", "core.untrackedCache=false",
            "-c", "diff.mnemonicPrefix=false",
            "-c", "diff.noprefix=false",
            "-c", "color.ui=never",
            "-c", "protocol.allow=never",
        ]
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["LC_ALL"] = "C"
        env.removeValue(forKey: "GIT_EXTERNAL_DIFF")

        return await AsyncProcess.run(
            executableURL: git,
            arguments: safePrefix + args,
            currentDirectoryURL: URL(fileURLWithPath: cwd),
            environment: env,
            timeoutSeconds: 3.5,
            maxOutputBytes: maxBytes
        )
    }

    private static func readDirtyFingerprints(git: URL, repoRoot: String) async -> [String: FileFingerprint] {
        let out = await runSafeGit(git, in: repoRoot, args: ["status", "--porcelain=v1", "-z", "-uall"])
        guard out.status == 0 else { return [:] }
        var map: [String: FileFingerprint] = [:]
        let entries = out.stdout.split(separator: 0, omittingEmptySubsequences: true)
        var idx = 0
        while idx < entries.count {
            guard let entry = String(data: Data(entries[idx]), encoding: .utf8), entry.count >= 4 else {
                idx += 1
                continue
            }
            let xy = String(entry.prefix(2))
            let path = String(entry.dropFirst(3))
            // Rename entries in porcelain -z emit a second NUL-terminated source path.
            if xy.contains("R") || xy.contains("C") {
                idx += 2
            } else {
                idx += 1
            }
            let statusCode = xy == "??" ? "?" : xy.trimmingCharacters(in: .whitespaces)
            let fullPath = (repoRoot as NSString).appendingPathComponent(path)
            var st = stat()
            if Darwin.lstat(fullPath, &st) == 0 {
                let ns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                map[path] = FileFingerprint(status: statusCode, mtimeNs: ns, size: Int64(st.st_size))
            } else {
                // Deleted file: fingerprint purely by status (never walks up parent directories to `/`).
                map[path] = FileFingerprint(status: statusCode.isEmpty ? "D" : statusCode, mtimeNs: 0, size: -1)
            }
        }
        return map
    }

    private static func parseNumstat(_ text: String) -> [DiffFile] {
        var result: [DiffFile] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let path = String(parts[2])
            if parts[0] == "-" || parts[1] == "-" {
                result.append(DiffFile(path: path, additions: 0, deletions: 0, isBinary: true))
            } else {
                let add = Int(parts[0]) ?? 0
                let del = Int(parts[1]) ?? 0
                result.append(DiffFile(path: path, additions: add, deletions: del, isBinary: false))
            }
        }
        return result
    }

    private static func appendPatch(
        _ chunk: String,
        to chunks: inout [String],
        bytes: inout Int,
        truncated: inout Bool
    ) {
        guard !truncated else { return }
        let size = chunk.utf8.count
        if bytes + size <= maxPatchBytes {
            chunks.append(chunk)
            bytes += size
        } else {
            let remaining = max(0, maxPatchBytes - bytes)
            if remaining > 0 {
                let prefix = String(decoding: chunk.utf8.prefix(remaining), as: UTF8.self)
                chunks.append(prefix)
                bytes += remaining
            }
            truncated = true
        }
    }
}
