import Darwin
import Foundation
import os

// MARK: - Discovered Process

package struct DiscoveredProcess: Equatable, Hashable, Sendable {
    package var pid: Int32
    package var ppid: Int32
    package var startMs: Int64
    package var agent: AgentID
    package var cwd: String
    package var branch: String?
    package var tty: String?
    package var hostBundleID: String?
    package var argv: [String]

    package init(
        pid: Int32,
        ppid: Int32,
        startMs: Int64,
        agent: AgentID,
        cwd: String,
        branch: String? = nil,
        tty: String? = nil,
        hostBundleID: String? = nil,
        argv: [String] = []
    ) {
        self.pid = pid
        self.ppid = ppid
        self.startMs = startMs
        self.agent = agent
        self.cwd = cwd
        self.branch = branch
        self.tty = tty
        self.hostBundleID = hostBundleID
        self.argv = argv
    }
}

// MARK: - Zero-Subprocess libproc Monitor

/// Fast, zero-subprocess macOS process inspector using `libproc` and `KERN_PROCARGS2`.
/// Fixes v46 bugs: preserves `[String]` argv intact (never splits paths containing spaces)
/// and pre-filters by executable basename BEFORE reading `KERN_PROCARGS2`.
package enum ProcessMonitor {
    private static let interpreterNames: Set<String> = [
        "node", "bun", "deno", "python", "python3", "ruby", "sh", "bash", "zsh", "env",
    ]

    private static let knownAgentBasenames: Set<String> = [
        "claude", "codex", "cursor-agent", "opencode", "qwen", "copilot", "pi", "droid",
    ]

    package static func scanAgents() -> [DiscoveredProcess] {
        let uid = getuid()
        let pids = allPIDs()
        var found: [DiscoveredProcess] = []

        for pid in pids where pid > 1 {
            guard let info = bsdInfo(pid: pid), info.pbi_uid == uid else { continue }
            guard let exePath = executablePath(pid: pid) else { continue }
            let base = URL(fileURLWithPath: exePath).lastPathComponent.lowercased()

            // Fast pre-filter: only pay for KERN_PROCARGS2 on known agents, versioned installs, or script interpreters.
            let lowerExe = exePath.lowercased()
            let candidate = knownAgentBasenames.contains(base)
                || interpreterNames.contains(base)
                || lowerExe.contains("/claude/versions/")
                || lowerExe.contains("/cursor-agent/versions/")
                || base.contains("claude")
                || base.contains("codex")
                || base.contains("opencode")
                || base.contains("copilot")
                || base.contains("cursor-agent")
                || base.contains("qwen")
                || base.contains("droid")
            guard candidate else { continue }

            let argv = arguments(pid: pid) ?? [exePath]
            guard let agent = matchAgent(executablePath: exePath, argv: argv) else { continue }
            // Never surface multi-session daemon services or one-shot non-interactive runs.
            if isServiceOrHeadlessRun(agent: agent, argv: argv) { continue }

            let tty = ttyPath(dev: info.e_tdev)
            // Cursor IDE main app / background helpers never become ghost rows without a TTY.
            if agent == .cursor && tty == nil { continue }

            let cwd = workingDirectory(pid: pid) ?? ""
            let startMs = Int64(info.pbi_start_tvsec) * 1000 + Int64(info.pbi_start_tvusec) / 1000
            let hostBundle = nearestHostBundleID(startingAt: Int32(info.pbi_ppid))
            let branch = GitDiffEngine.quickBranch(cwd: cwd)

            found.append(DiscoveredProcess(
                pid: pid,
                ppid: Int32(info.pbi_ppid),
                startMs: startMs,
                agent: agent,
                cwd: SessionKey.normalizePath(cwd),
                branch: branch,
                tty: tty,
                hostBundleID: hostBundle,
                argv: argv
            ))
        }
        return found
    }

    /// Returns the process start time in epoch milliseconds (for PID-reuse protection on hook sessions).
    package static func processStartMs(pid: Int32) -> Int64? {
        guard pid > 1, let info = bsdInfo(pid: pid) else { return nil }
        return Int64(info.pbi_start_tvsec) * 1000 + Int64(info.pbi_start_tvusec) / 1000
    }

    /// Walks up from `startPID` (used by `pulse-hook`) to find the enclosing agent process PID.
    package static func findAncestorAgentPID(for agent: AgentID, startingAt startPID: Int32 = getppid()) -> Int32 {
        var current = startPID
        for _ in 0..<16 {
            guard current > 1, let info = bsdInfo(pid: current) else { break }
            if let exePath = executablePath(pid: current) {
                let argv = arguments(pid: current) ?? [exePath]
                if matchAgent(executablePath: exePath, argv: argv) == agent {
                    if isServiceProcess(agent: agent, argv: argv) {
                        return 0
                    }
                    return current
                }
            }
            let parent = Int32(info.pbi_ppid)
            if parent == current { break }
            current = parent
        }
        return 0
    }

    /// Checks whether a session's recorded PID is still alive and still running the same agent.
    package static func isStillRunning(pid: Int32, agent: AgentID, expectedStartMs: Int64? = nil) -> Bool {
        guard pid > 1 else { return false }
        guard Darwin.kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard let info = bsdInfo(pid: pid) else { return false }
        if let expectedStartMs {
            let actualStart = Int64(info.pbi_start_tvsec) * 1000 + Int64(info.pbi_start_tvusec) / 1000
            if actualStart > expectedStartMs + 5_000 {
                return false // PID was reused by a newer process
            }
        }
        guard let exePath = executablePath(pid: pid) else { return false }
        let argv = arguments(pid: pid) ?? [exePath]
        return matchAgent(executablePath: exePath, argv: argv) == agent
    }

    /// Pure matching logic — preserves `[String]` argv intact (safe with paths containing spaces!).
    package static func matchAgent(executablePath: String, argv: [String]) -> AgentID? {
        let exeBase = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        let firstArg = argv.first ?? executablePath
        let firstBase = URL(fileURLWithPath: firstArg).lastPathComponent.lowercased()

        // Deny list: common non-agent binaries & desktop IDE UI processes.
        let deniedBasenames: Set<String> = [
            "pip", "pip3", "pinentry", "pinentry-mac", "ping", "pico", "pidof",
            "pulsebar", "pulse-hook", "pulseqa", "cursor", "code", "codex.app",
        ]
        if deniedBasenames.contains(exeBase) && !interpreterNames.contains(exeBase) {
            return nil
        }
        // Reject Cursor.app (now Grok Build.app) / Codex.app Electron helper processes.
        let lowerPath = executablePath.lowercased()
        if ["cursor.app/contents/", "grok build.app/contents/", "codex.app/contents/"].contains(where: lowerPath.contains) {
            return nil
        }

        // Native versioned Claude & Cursor CLI installers (`~/.local/share/{claude,cursor-agent}/versions/...`).
        if lowerPath.contains("/claude/versions/") {
            return .claude
        }
        if lowerPath.contains("/cursor-agent/versions/") {
            return .cursor
        }

        // Direct binary match (handles platform-suffixed binaries like `codex-aarch64-apple-darwin`).
        if let direct = matchToken(exeBase) { return direct }
        if let direct = matchToken(firstBase) { return direct }

        // Script interpreter (node/bun/python/etc.): inspect script path argument cleanly without space-splitting!
        if interpreterNames.contains(exeBase) {
            // Node's `process.title = "pi"` overwrites argv[0] leaving remaining args empty.
            if firstBase == "pi" { return .pi }

            let valueFlags: Set<String> = [
                "-r", "--require", "--loader", "--import", "--conditions", "--env-file",
                "-C", "--cwd", "--config", "-e", "--eval", "-p", "--print",
            ]
            var skipNext = false
            for arg in argv.dropFirst() {
                if skipNext {
                    skipNext = false
                    continue
                }
                if arg.isEmpty { continue }
                if arg.hasPrefix("-") {
                    if valueFlags.contains(arg) { skipNext = true }
                    continue
                }
                let scriptBase = URL(fileURLWithPath: arg).lastPathComponent.lowercased()
                if let matched = matchToken(scriptBase) { return matched }
                let lowerArg = arg.lowercased()
                if lowerArg.contains("/@anthropic-ai/claude-code/") || lowerArg.contains("/claude/versions/") { return .claude }
                if lowerArg.contains("/@openai/codex/") { return .codex }
                if lowerArg.contains("/cursor-agent/") { return .cursor }
                if lowerArg.hasSuffix("/opencode") || lowerArg.contains("/opencode-ai/") || lowerArg.contains("/opencode/bin/") { return .opencode }
                if lowerArg.contains("/@github/copilot") { return .copilot }
                if lowerArg.contains("/@qwen-code/") { return .qwen }
                if lowerArg.contains("/@mariozechner/pi-coding-agent/") || lowerArg.hasSuffix("/pi") { return .pi }
                if lowerArg.contains("/factory-droid/") || lowerArg.hasSuffix("/droid") { return .droid }
                break
            }
        }
        return nil
    }

    /// Strips interpreter binary, interpreter flags, and script path when invoked via `node`/`bun`/etc.
    private static func effectiveArgs(from argv: [String]) -> [String] {
        guard let first = argv.first else { return [] }
        let base = URL(fileURLWithPath: first).lastPathComponent.lowercased()
        guard interpreterNames.contains(base) else { return Array(argv.dropFirst()) }
        let valueFlags: Set<String> = [
            "-r", "--require", "--loader", "--import", "--conditions", "--env-file",
            "-C", "--cwd", "--config", "-e", "--eval",
        ]
        var idx = 1
        var skipNext = false
        while idx < argv.count {
            let arg = argv[idx]
            idx += 1
            if skipNext {
                skipNext = false
                continue
            }
            if arg.isEmpty { continue }
            if arg.hasPrefix("-") {
                if !arg.contains("=") && valueFlags.contains(arg) { skipNext = true }
                continue
            }
            // `arg` is the script path; everything after it belongs to the agent CLI itself.
            return Array(argv[idx...])
        }
        return []
    }

    /// True if process is a non-interactive one-shot invocation (e.g. `claude -p`, `codex exec`).
    package static func isNonInteractiveRun(agent: AgentID, argv: [String]) -> Bool {
        let args = effectiveArgs(from: argv)
        switch agent {
        case .claude:
            let hasPrint = args.contains("-p") || args.contains("--print")
            let hasPromptTool = args.contains { $0 == "--permission-prompt-tool" || $0.hasPrefix("--permission-prompt-tool=") }
            return hasPrint && !hasPromptTool
        case .codex:
            return firstSubcommand(args) == "exec"
        case .cursor:
            return args.contains("-p") || args.contains("--print")
        case .copilot:
            return args.contains("-p") || args.contains("--prompt")
        case .qwen:
            return args.contains("-p") || args.contains("--prompt")
        case .pi:
            return args.contains("-p") || args.contains("--print")
                || flagValue(args, "--mode") == "json"
                || flagValue(args, "--mode") == "print"
        case .droid:
            return firstSubcommand(args) == "exec"
        case .opencode:
            return firstSubcommand(args) == "run"
        }
    }

    package static func isServiceProcess(agent: AgentID, argv: [String]) -> Bool {
        let args = effectiveArgs(from: argv)
        switch agent {
        case .claude:
            return firstSubcommand(args) == "daemon"
                || args.contains("--bg-pty-host")
                || args.contains("--bg-spare")
        case .codex:
            return firstSubcommand(args) == "app-server" || firstSubcommand(args) == "mcp-server"
        case .opencode:
            return firstSubcommand(args) == "serve" || firstSubcommand(args) == "web"
        default:
            return false
        }
    }

    private static func isServiceOrHeadlessRun(agent: AgentID, argv: [String]) -> Bool {
        isServiceProcess(agent: agent, argv: argv) || isNonInteractiveRun(agent: agent, argv: argv)
    }

    private static func isPlatformOrVersionSuffix(_ suffix: Substring) -> Bool {
        guard !suffix.isEmpty else { return false }
        if suffix.contains("mcp") || suffix.contains("server") || suffix.contains("lsp") || suffix.contains("helper") {
            return false
        }
        if suffix.first?.isNumber == true { return true }
        return suffix.contains("darwin") || suffix.contains("arm64") || suffix.contains("aarch64")
            || suffix.contains("x86_64") || suffix.contains("macos") || suffix == "cli"
    }

    private static func matchToken(_ token: String) -> AgentID? {
        switch token {
        case "claude", "claude-code": return .claude
        case "codex": return .codex
        case "cursor-agent": return .cursor
        case "opencode": return .opencode
        case "qwen", "qwen-code": return .qwen
        case "copilot", "github-copilot": return .copilot
        case "pi": return .pi
        case "droid": return .droid
        default:
            if token.hasPrefix("codex-"), isPlatformOrVersionSuffix(token.dropFirst("codex-".count)) { return .codex }
            if token.hasPrefix("claude-"), isPlatformOrVersionSuffix(token.dropFirst("claude-".count)) { return .claude }
            if token.hasPrefix("opencode-"), isPlatformOrVersionSuffix(token.dropFirst("opencode-".count)) { return .opencode }
            if token.hasPrefix("cursor-agent-"), isPlatformOrVersionSuffix(token.dropFirst("cursor-agent-".count)) { return .cursor }
            if token.hasPrefix("droid-"), isPlatformOrVersionSuffix(token.dropFirst("droid-".count)) { return .droid }
            return nil
        }
    }

    private static func firstSubcommand(_ args: [String]) -> String? {
        let valueFlags: Set<String> = [
            "-m", "--model", "-c", "--config", "-p", "--profile",
            "-C", "--cd", "--cwd", "-s", "--sandbox", "-a", "--ask-for-approval",
            "--approval-mode", "--reasoning-effort",
        ]
        var skipNext = false
        for arg in args {
            if skipNext {
                skipNext = false
                continue
            }
            if arg.isEmpty { continue }
            if arg.hasPrefix("-") {
                if !arg.contains("=") && valueFlags.contains(arg) {
                    skipNext = true
                }
                continue
            }
            return arg.lowercased()
        }
        return nil
    }

    private static func flagValue(_ args: [String], _ flag: String) -> String? {
        for (i, arg) in args.enumerated() {
            if arg == flag, i + 1 < args.count { return args[i + 1].lowercased() }
            if arg.hasPrefix(flag + "=") { return String(arg.dropFirst(flag.count + 1)).lowercased() }
        }
        return nil
    }

    // MARK: - Host App & Controlling TTY Helpers

    package static func nearestHostBundleID(startingAt startPID: Int32) -> String? {
        var current = startPID
        for _ in 0..<18 {
            guard current > 1 else { break }
            if let path = executablePath(pid: current),
               let bundleID = HostAppKind.bundleID(forExecutablePath: path)
            {
                return bundleID
            }
            guard let info = bsdInfo(pid: current) else { break }
            let parent = Int32(info.pbi_ppid)
            if parent == current { break }
            current = parent
        }
        return nil
    }

    package static func controllingTTY(of pid: Int32) -> String? {
        guard pid > 1, let info = bsdInfo(pid: pid) else { return nil }
        return ttyPath(dev: info.e_tdev)
    }

    package static func executablePath(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        let bytes = buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    package static func workingDirectory(pid: Int32) -> String? {
        var vnode = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let res = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, size)
        guard res == size else { return nil }
        return withUnsafeBytes(of: &vnode.pvi_cdir.vip_path) { raw in
            let ptr = raw.bindMemory(to: CChar.self).baseAddress!
            let path = String(cString: ptr)
            return path.isEmpty ? nil : path
        }
    }

    package static func arguments(pid: Int32) -> [String]? {
        var argmax: Int32 = 0
        var mibMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var maxLen = MemoryLayout<Int32>.size
        guard sysctl(&mibMax, 2, &argmax, &maxLen, nil, 0) == 0, argmax > 0 else { return nil }

        let cap = min(Int(argmax), 256 * 1024)
        var buffer = [UInt8](repeating: 0, count: cap)
        var size = cap
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else {
            return nil
        }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0, argc < 2048 else { return nil }

        var idx = MemoryLayout<Int32>.size
        // Skip exec_path C-string
        while idx < size && buffer[idx] != 0 { idx += 1 }
        // Skip trailing NUL padding
        while idx < size && buffer[idx] == 0 { idx += 1 }

        var args: [String] = []
        args.reserveCapacity(Int(argc))
        for _ in 0..<argc {
            guard idx < size else { break }
            let start = idx
            while idx < size && buffer[idx] != 0 { idx += 1 }
            args.append(String(decoding: buffer[start..<idx], as: UTF8.self))
            idx += 1
        }
        return args.isEmpty ? nil : args
    }

    private static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        // It answers with how many it wrote, not how many bytes.
        let written = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return Array(pids.prefix(Int(max(0, written))))
    }

    private static func bsdInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        return res == size ? info : nil
    }

    private static func ttyPath(dev: UInt32) -> String? {
        guard dev != 0 && dev != UInt32.max else { return nil }
        var nameBuf = [CChar](repeating: 0, count: 64)
        guard devname_r(dev_t(bitPattern: dev), S_IFCHR, &nameBuf, Int32(nameBuf.count)) != nil else {
            return nil
        }
        let bytes = nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = String(decoding: bytes, as: UTF8.self)
        guard !name.isEmpty, name != "??" else { return nil }
        return "/dev/\(name)"
    }
}
