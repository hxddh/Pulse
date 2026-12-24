import Darwin
import Foundation

/// Agent processes, read from the kernel's process table.
///
/// libproc and `sysctl` only — no `ps`, no `lsof`, no subprocess, no
/// privacy prompt. Two jobs:
///
/// - **discovery** (`scan`, every 30 s and at launch and wake): find the
///   agent processes this user runs, so a session that started before Pulse
///   was running shows as a process-only row until its next hook event;
/// - **matching** (`match(args:)`): which agent a command line is, by the
///   catalog's process rule — shared with the hook, which walks its own
///   parent chain to find the agent's pid.
///
/// Liveness (`isAlive`) is the exit watch's fallback; the exit itself
/// arrives through kqueue (`ProcessExitWatch`).
package enum AgentProcesses {
    /// One agent process — or, when an agent runs as a wrapper and its
    /// child (`codex` → the native `codex`), one family: `pid` is the
    /// top-most matching process and `family` holds every matching pid.
    package struct Hit: Equatable, Sendable {
        package var agent: AgentID
        package var pid: Int32
        package var family: [Int32]
        /// The working directory, when it names user work (`usefulWorkingDirectory`).
        package var cwd: String = ""
        /// Git branch resolved from `cwd`'s `.git/HEAD`; "" when unknown or detached.
        package var branch: String = ""
        /// Kernel tty name without `/dev/` (`ttys004`); "" when none.
        package var tty: String = ""
        package var startedMs: Int64 = 0
        package var viaWarp = false
        package var hostApp: HostAppKind? = nil

        package init(
            agent: AgentID,
            pid: Int32,
            family: [Int32] = [],
            cwd: String = "",
            branch: String = "",
            tty: String = "",
            startedMs: Int64 = 0,
            viaWarp: Bool = false,
            hostApp: HostAppKind? = nil
        ) {
            self.agent = agent
            self.pid = pid
            self.family = family.isEmpty ? [pid] : family
            self.cwd = cwd
            self.branch = branch
            self.tty = tty
            self.startedMs = startedMs
            self.viaWarp = viaWarp
            self.hostApp = hostApp
        }
    }

    /// One row of the process table as the scan read it — the pure input of
    /// `hits(in:cwd:)`.
    package struct Proc: Equatable, Sendable {
        package var pid: Int32
        package var ppid: Int32
        /// The command line as `commandLine(path:argv:)` joins it — the
        /// executable path, then argv after argv[0] — the shape
        /// `match(args:)` reads.
        package var args: String
        package var tty: String = ""
        package var startedMs: Int64 = 0

        package init(pid: Int32, ppid: Int32, args: String, tty: String = "", startedMs: Int64 = 0) {
            self.pid = pid
            self.ppid = ppid
            self.args = args
            self.tty = tty
            self.startedMs = startedMs
        }
    }

    /// A parent chain longer than this is not a chain.
    package static let maxDepth = 32

    // MARK: - Discovery

    /// The agent processes this user runs, or nil when the process table
    /// could not be read at all (the caller keeps what it had: a failed read
    /// never removes a row).
    package static func scan() -> [Hit]? {
        guard let table = processTable() else { return nil }
        return hits(in: table, cwd: workingDirectory(of:))
    }

    /// Pure: which rows of `table` are agents, collapsed into families, with
    /// the handles Focus needs from the parent chain.
    ///
    /// A process the catalog calls a service (`isService`) is left out.
    package static func hits(
        in table: [Proc],
        cwd: (Int32) -> String,
        serviceArguments: (AgentID) -> [String] = AgentProcesses.serviceArguments(of:),
        serviceBasenames: (AgentID) -> [String] = AgentProcesses.serviceBasenames(of:),
        branch: (String) -> String = GitBranch.resolve
    ) -> [Hit] {
        var byPid: [Int32: Proc] = [:]
        for proc in table { byPid[proc.pid] = proc }
        var matched: [Int32: AgentID] = [:]
        for proc in table {
            // Warp's own helpers carry agent-looking argv; they are the
            // terminal, not a session.
            if isWarpApp(proc.args) { continue }
            guard let agent = match(args: proc.args) else { continue }
            // A service serves many sessions and outlives each: it is not
            // one, so it is no process-only row either.
            if isService(args: proc.args, arguments: serviceArguments(agent), basenames: serviceBasenames(agent)) { continue }
            // Started ahead of any session, or running one its own hook
            // names: never a row of its own.
            if isService(args: proc.args, arguments: agent.spec.process.unclaimedArguments) { continue }
            matched[proc.pid] = agent
        }

        func ancestors(of pid: Int32) -> [Proc] {
            var out: [Proc] = []
            var seen: Set<Int32> = [pid]
            var current = byPid[pid]?.ppid ?? 0
            while current > 1, out.count < maxDepth, seen.insert(current).inserted, let proc = byPid[current] {
                out.append(proc)
                current = proc.ppid
            }
            return out
        }

        // A matching process whose ancestor is the same agent belongs to
        // that ancestor's family.
        var roots: [Int32: [Int32]] = [:]
        for (pid, agent) in matched {
            let root = ancestors(of: pid).last { matched[$0.pid] == agent }?.pid ?? pid
            roots[root, default: []].append(pid)
        }

        var out: [Hit] = []
        for (root, members) in roots {
            guard let proc = byPid[root], let agent = matched[root] else { continue }
            let chain = [proc] + ancestors(of: root)
            var hit = Hit(agent: agent, pid: root, family: members.sorted())
            hit.startedMs = proc.startedMs
            hit.tty = chain.lazy.map(\.tty).first { !$0.isEmpty } ?? ""
            hit.viaWarp = chain.contains { isWarpApp($0.args) }
            hit.hostApp = chain.lazy.compactMap { hostApp(in: $0.args) }.first
            hit.cwd = usefulWorkingDirectory(cwd(root))
            if !hit.cwd.isEmpty { hit.branch = branch(hit.cwd) }
            out.append(hit)
        }
        return out.sorted { ($0.agent.rawValue, $0.pid) < ($1.agent.rawValue, $1.pid) }
    }

    private static func isWarpApp(_ args: String) -> Bool {
        args.contains("Warp.app") || args.contains("WarpPreview.app")
    }

    package static func hostApp(in args: String) -> HostAppKind? {
        HostAppKind(path: args)
    }

    // MARK: - Services

    /// The arguments that make an agent's process a long-lived service
    /// that serves many sessions (`codex app-server`, `opencode serve`, a
    /// daemon flag) rather than one session — read here and by the hook
    /// (`HookLanding.agentPID`), set in each adapter's process rule.
    package static func serviceArguments(of agent: AgentID) -> [String] {
        agent.spec.process.serviceArguments
    }

    /// Executable or retitled basenames that always represent a service
    /// (`pi-rpc`), never a standalone interactive session.
    package static func serviceBasenames(of agent: AgentID) -> [String] {
        agent.spec.process.serviceBasenames
    }

    /// Whether a command line (`commandLine(path:argv:)`) runs the agent as
    /// a service. A needle that starts with `-` is a flag and matches any
    /// whole argument (or a consecutive two-token flag/value pair such as
    /// `"--mode json"`); any other is a subcommand and matches only the first
    /// argument that is not a flag, so `codex exec restart the app-server`
    /// is a session. The program (and an interpreter's script) is never an
    /// argument, unless its basename is listed in `basenames` (`pi-rpc`). Pure.
    package static func isService(args: String, arguments needles: [String], basenames: [String] = []) -> Bool {
        guard !needles.isEmpty || !basenames.isEmpty else { return false }
        let tokens = args.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let exe = tokens.first else { return false }
        var programs = [exe]
        var restStart = 1
        if let found = interpreterScript(in: tokens) {
            programs.append(found.script)
            restStart = found.index + 1
        }
        if !basenames.isEmpty {
            for program in programs {
                let base = (program as NSString).lastPathComponent
                if basenames.contains(where: { $0.caseInsensitiveCompare(base) == .orderedSame }) {
                    return true
                }
            }
        }
        guard !needles.isEmpty else { return false }
        let rest = restStart < tokens.count ? Array(tokens[restStart...]) : []
        let subcommand = rest.first { !$0.hasPrefix("-") }
        return needles.contains { needle in
            if needle.contains(" ") {
                let pair = needle.split(whereSeparator: \.isWhitespace).map(String.init)
                guard pair.count == 2 else { return false }
                return zip(rest, rest.dropFirst()).contains { $0 == pair[0] && $1 == pair[1] }
            }
            return needle.hasPrefix("-") ? rest.contains(needle) : subcommand == needle
        }
    }

    // MARK: - Matching

    /// Process rules in roster order — the first matching rule wins.
    private static let rules: [(id: AgentID, rule: AgentProcessRule)] =
        Agents.all.map { ($0.id, $0.process) }

    /// Interpreters whose first non-flag argument is the program they run
    /// (`node /opt/homebrew/bin/copilot`).
    package static let interpreters: Set<String> = ["node", "nodejs", "bun", "deno", "tsx"]

    /// Interpreter flags that evaluate inline code (no script file follows).
    private static let interpreterEvalFlags: Set<String> = ["-e", "--eval", "-p", "--print"]

    /// Interpreter flags that take a following argument token before the script.
    /// `--inspect` / `--inspect-brk` are not among them: their address is
    /// only ever attached with `=` (`node --inspect pi.js` runs `pi.js`).
    private static let interpreterValueFlags: Set<String> = [
        "-r", "--require", "--import", "--loader", "--experimental-loader",
        "--env-file", "--env-file-if-exists", "--conditions", "-C",
        "--config", "-c", "--cwd", "--preload",
        "--max-old-space-size", "--title",
    ]

    /// Package-manager subcommands of `bun`/`deno` whose argument is a package
    /// script name (`bun run pi`), not a direct executable path.
    private static let interpreterSubcommands: Set<String> = [
        "run", "test", "x", "exec", "eval", "repl", "install", "add", "remove",
    ]

    /// When `tokens.first` is a known JS/TS interpreter, find the script token
    /// it actually executes (skipping interpreter flags and their values).
    package static func interpreterScript(in tokens: [String]) -> (script: String, index: Int)? {
        guard let exe = tokens.first else { return nil }
        let base = (exe as NSString).lastPathComponent.lowercased()
        guard interpreters.contains(base) else { return nil }
        var index = 1
        while index < tokens.count {
            let token = tokens[index]
            if token == "--" {
                index += 1
                break
            }
            if interpreterEvalFlags.contains(token) { return nil }
            if interpreterValueFlags.contains(token) {
                index += 2
                continue
            }
            if token.hasPrefix("-") {
                index += 1
                continue
            }
            if (base == "bun" || base == "deno"), interpreterSubcommands.contains(token.lowercased()) {
                return nil
            }
            return (token, index)
        }
        return index < tokens.count ? (tokens[index], index) : nil
    }

    /// A deny needle with a `/` is a path fragment of the program; one
    /// without names the program itself — the start of its basename — so a
    /// folder on the way (`/Users/pixel/…/pi`) denies nothing.
    private static func denies(_ needle: String, _ program: String) -> Bool {
        if needle.contains("/") { return program.contains(needle) }
        let base = (program as NSString).lastPathComponent.lowercased()
        return base.hasPrefix(needle.lowercased())
    }

    /// The agent a command line (executable path, then argv) belongs to.
    ///
    /// Path fragments are matched only against the program itself — the
    /// executable, and for an interpreter its script — and only at a path
    /// component boundary: `/opt/homebrew/bin/pinentry-mac` is not Pi, a
    /// `claude-*` helper is not Claude, and a file argument under a folder
    /// named `opencode` is not OpenCode. The deny list reads the programs
    /// too (`pi ./pipeline.ts` is Pi, not pip); only `argvDenyNeedles`
    /// read the whole line.
    package static func match(args: String) -> AgentID? {
        let tokens = args.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let exe = tokens.first else { return nil }
        var programs = [exe]
        if let found = interpreterScript(in: tokens) {
            programs.append(found.script)
        }
        for (id, rule) in rules {
            if rule.denyNeedles.contains(where: { needle in programs.contains { denies(needle, $0) } }) { continue }
            if rule.argvDenyNeedles.contains(where: { args.contains($0) }) { continue }
            if rule.pathNeedles.contains(where: { needle in programs.contains { containsComponent($0, needle) } }) {
                return id
            }
            for program in programs {
                let base = (program as NSString).lastPathComponent
                guard rule.basenames.contains(where: { $0.caseInsensitiveCompare(base) == .orderedSame }) else { continue }
                // A short bare name (`pi`) is evidence only where the rule
                // says so.
                if !rule.pathNeedles.isEmpty, base.count <= 3, !rule.allowBareBasename { continue }
                return id
            }
        }
        return nil
    }

    /// Whether `needle` occurs in `path` on path-component boundaries: it
    /// starts the path or follows a `/` (or starts with `/` itself), and it
    /// ends the path or is followed by `/`, `@`, or a `-` and a version
    /// digit (or ends with `/` or `@` itself).
    package static func containsComponent(_ path: String, _ needle: String) -> Bool {
        guard !needle.isEmpty else { return false }
        var searchStart = path.startIndex
        while searchStart < path.endIndex,
              let found = path.range(of: needle, range: searchStart..<path.endIndex) {
            let startOK = needle.hasPrefix("/") || needle.hasPrefix("@")
                || found.lowerBound == path.startIndex
                || path[path.index(before: found.lowerBound)] == "/"
            var endOK = needle.hasSuffix("/") || needle.hasSuffix("@") || found.upperBound == path.endIndex
            if !endOK {
                let next = path[found.upperBound]
                if next == "/" || next == "@" {
                    endOK = true
                } else if next == "-" {
                    let after = path.index(after: found.upperBound)
                    endOK = after < path.endIndex && path[after].isNumber
                }
            }
            if startOK && endOK { return true }
            searchStart = path.index(after: found.lowerBound)
        }
        return false
    }

    /// One command line from its parts: the executable path (or argv[0]
    /// when the path is unknown), then the arguments after argv[0].
    ///
    /// An interpreter whose arguments are all gone is a program that renamed
    /// itself: Node's `process.title = "pi"` overwrites argv in place on
    /// macOS, so the kernel reports `node` with argv `["pi", "", …]`. Its
    /// argv[0] is then the program — `node pi` — so `match(args:)` sees the
    /// script it would otherwise miss.
    package static func commandLine(path: String, argv: [String]) -> String {
        let program = path.isEmpty ? (argv.first ?? "") : path
        var rest = Array(argv.dropFirst()).filter { !$0.isEmpty }
        if !path.isEmpty, rest.isEmpty, let title = argv.first?.trimmingCharacters(in: .whitespaces), !title.isEmpty {
            let exe = (path as NSString).lastPathComponent.lowercased()
            let named = (title as NSString).lastPathComponent.lowercased()
            if interpreters.contains(exe), named != exe, !interpreters.contains(named) {
                rest = [title]
            }
        }
        return ([program] + rest).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - The table (libproc)

    /// Every process this user runs: pid, parent, executable and argv, tty,
    /// start. Nil when the pid list itself could not be read.
    package static func processTable() -> [Proc]? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let got = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, Int32(raw.count))
        }
        guard got > 0 else { return nil }
        let me = getuid()
        var argvBuffer = [UInt8](repeating: 0, count: argumentsMax())
        var table: [Proc] = []
        for pid in pids.prefix(Int(got)) where pid > 1 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == me else { continue }
            let args = commandLine(path: executablePath(of: pid), argv: argv(of: pid, buffer: &argvBuffer) ?? [])
            guard !args.isEmpty else { continue }
            let started = Int64(info.pbi_start_tvsec) * 1000 + Int64(info.pbi_start_tvusec) / 1000
            table.append(Proc(
                pid: pid,
                ppid: Int32(bitPattern: info.pbi_ppid),
                args: args,
                tty: ttyName(info.e_tdev),
                startedMs: started
            ))
        }
        return table
    }

    package static func executablePath(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The process's current directory (`PROC_PIDVNODEPATHINFO`); "" when
    /// it cannot be read.
    package static func workingDirectory(of pid: Int32) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    /// `ttys004` for a controlling terminal device, "" for none.
    package static func ttyName(_ device: UInt32) -> String {
        guard device != 0, device != UInt32.max,
              let name = devname(dev_t(bitPattern: device), S_IFCHR)
        else { return "" }
        let value = String(cString: name)
        return value.isEmpty || value == "??" ? "" : value
    }

    // MARK: - Reused pids

    /// What a live pid is now: its command line and when it started.
    package struct Identity: Equatable, Sendable {
        package var args: String
        package var startedMs: Int64

        package init(args: String, startedMs: Int64) {
            self.args = args
            self.startedMs = startedMs
        }
    }

    /// A process that started this long after the event that named its pid
    /// is still that process: the kernel's start time and the hook's clock
    /// are read at different moments.
    package static let startSlackMs: Int64 = 2_000

    /// Whether a session's recorded pid is still the process that ran its
    /// hook. Pure. False when the pid now runs a *different* agent, or a
    /// process that started after the first event that named it (`since`) —
    /// the pid was reused. An unknown identity (it could not be read) is
    /// given the benefit of the doubt; so is a program no rule knows (the
    /// hook records its direct parent when no ancestor is the agent).
    package static func stillRuns(agent: AgentID, since: Int64, identity: Identity?) -> Bool {
        guard let identity else { return true }
        if since > 0, identity.startedMs > 0, identity.startedMs > since + startSlackMs { return false }
        if let other = match(args: identity.args), other != agent { return false }
        return true
    }

    /// The command line and start time of `pid`; nil when either cannot be
    /// read (another user's process, one that just exited). `buffer` is
    /// the `KERN_PROCARGS2` buffer (`argumentsMax()`), reused across calls;
    /// an empty one is sized here.
    package static func identity(of pid: Int32, buffer: inout [UInt8]) -> Identity? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: argumentsMax()) }
        let args = commandLine(path: executablePath(of: pid), argv: argv(of: pid, buffer: &buffer) ?? [])
        let started = Int64(info.pbi_start_tvsec) * 1000 + Int64(info.pbi_start_tvusec) / 1000
        return Identity(args: args, startedMs: started)
    }

    /// Liveness only — no signal is sent.
    package static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    // MARK: - argv (`KERN_PROCARGS2`)

    /// `KERN_ARGMAX`: the size one `KERN_PROCARGS2` buffer needs. A walk
    /// over many pids allocates one buffer this size and reuses it.
    package static func argumentsMax() -> Int {
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        let ok = mib.withUnsafeMutableBufferPointer { buffer -> Bool in
            sysctl(buffer.baseAddress, UInt32(buffer.count), &argmax, &size, nil, 0) == 0
        }
        return ok && argmax > 0 ? Int(argmax) : 256 * 1024
    }

    /// A process's argv, from `sysctl(KERN_PROCARGS2)`, read into `buffer`
    /// (sized by `argumentsMax()`, reused across a walk).
    package static func argv(of pid: Int32, buffer: inout [UInt8]) -> [String]? {
        guard pid > 1, !buffer.isEmpty else { return nil }
        var size = buffer.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        let ok = mib.withUnsafeMutableBufferPointer { names -> Bool in
            buffer.withUnsafeMutableBytes { raw -> Bool in
                sysctl(names.baseAddress, UInt32(names.count), raw.baseAddress, &size, nil, 0) == 0
            }
        }
        guard ok, size > 0 else { return nil }
        return parseProcArgv(Array(buffer.prefix(size)))
    }

    /// `KERN_PROCARGS2` bytes: argc (a 32-bit little-endian int), the exec
    /// path, NUL padding, then argc NUL-terminated argv strings.
    package static func parseProcArgv(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard argc > 0 else { return nil }
        var index = 4
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var args: [String] = []
        var start = index
        while index < bytes.count, args.count < argc {
            if bytes[index] == 0 {
                args.append(String(decoding: bytes[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return args.isEmpty ? nil : args
    }

    // MARK: - Working directories

    /// Keep only paths that can identify user work. `/`, the home folder,
    /// app bundles and support folders are implementation context, not a
    /// project.
    package static func usefulWorkingDirectory(_ raw: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), path != "/" else { return "" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path != home, path != home + "/" else { return "" }
        let excluded = [
            "/Applications/", "/System/", "/Library/",
            home + "/Library/", "/private/var/", "/var/",
        ]
        guard !excluded.contains(where: path.hasPrefix) else { return "" }
        return path
    }
}
