import Darwin
import Foundation

// MARK: - Host App Taxonomy (Fixed Bundle IDs)

package enum HostAppKind: String, CaseIterable, Codable, Sendable {
    case terminal
    case iterm2
    case ghostty
    case warp
    case wezterm
    case kitty
    case alacritty
    case vsCode
    case cursor
    case windsurf
    case zed
    case jetbrains
    case codexApp
    case claudeApp
    case openCodeApp

    package var isEditor: Bool {
        switch self {
        case .vsCode, .cursor, .windsurf, .zed, .jetbrains: true
        default: false
        }
    }

    package var bundleIDs: [String] {
        switch self {
        case .terminal: ["com.apple.Terminal"]
        case .iterm2: ["com.googlecode.iterm2"]
        case .ghostty: ["com.mitchellh.ghostty"]
        case .warp: ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview", "dev.warp.Warp"]
        case .wezterm: ["com.github.wez.wezterm"]
        case .kitty: ["net.kovidgoyal.kitty"]
        case .alacritty: ["org.alacritty"]
        case .vsCode: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
        case .cursor: ["com.todesktop.230313mzl4w4u92"]
        case .windsurf: ["com.exafunction.windsurf"]
        case .zed: ["dev.zed.Zed", "dev.zed.Zed-Preview"]
        case .jetbrains: [
            "com.jetbrains.intellij",
            "com.jetbrains.intellij.ce",
            "com.jetbrains.pycharm",
            "com.jetbrains.pycharm.ce",
            "com.jetbrains.WebStorm",
            "com.jetbrains.goland",
            "com.jetbrains.CLion",
            "com.jetbrains.rider",
            "com.jetbrains.rustrover",
            "com.jetbrains.PhpStorm",
            "com.jetbrains.rubymine",
            "com.jetbrains.datagrip",
            "com.jetbrains.fleet",
            "com.google.android.studio",
        ]
        case .codexApp: ["com.openai.codex", "com.openai.chat"]
        case .claudeApp: ["com.anthropic.claudefordesktop"]
        case .openCodeApp: ["ai.opencode.desktop"]
        }
    }

    package static func fromBundleID(_ bundleID: String) -> HostAppKind? {
        for kind in allCases {
            if kind.bundleIDs.contains(bundleID) { return kind }
        }
        return nil
    }

    package static func fromTermProgram(_ program: String) -> HostAppKind? {
        switch program.lowercased() {
        case "apple_terminal": return .terminal
        case "iterm.app": return .iterm2
        case "ghostty": return .ghostty
        case "warpterminal": return .warp
        case "wezterm": return .wezterm
        case "kitty": return .kitty
        case "alacritty": return .alacritty
        case "vscode": return .vsCode
        case "zed": return .zed
        default: return nil
        }
    }

    package static func bundleID(forExecutablePath path: String) -> String? {
        guard let appRange = path.range(of: ".app/") else { return nil }
        let appRoot = String(path[..<appRange.lowerBound]) + ".app"
        let plistPath = appRoot + "/Contents/Info.plist"
        guard let dict = NSDictionary(contentsOfFile: plistPath),
              let bid = dict["CFBundleIdentifier"] as? String,
              !bid.isEmpty
        else { return nil }
        return bid
    }
}

// MARK: - Landing Plan & Validators

package enum LandingPrecision: String, Equatable, Hashable, Codable, Sendable {
    case exact
    case window
    case app
    case attach
    case none
}

package enum LandingStep: Equatable, Hashable, Sendable {
    case tmux(pane: String, socket: String?, outerBundles: [String])
    case zellij(pane: String, session: String, outerBundles: [String])
    case wezterm(pane: String, socket: String?)
    case kitty(window: String, socket: String)
    case itermSession(id: String)
    case ghosttyTTY(tty: String)
    case warpURL(url: String)
    case terminalOrITermTTY(tty: String, preferred: HostAppKind?)
    case codexThread(url: String, bundles: [String])
    case axWindow(cwd: String, bundles: [String])
    case editorFolder(cwd: String, bundles: [String])
    case activateRunningApp(bundles: [String])
    case activateProcessOwner(pid: Int32)
}

package struct LandingPlan: Equatable, Hashable, Sendable {
    package var steps: [LandingStep]
    package var precision: LandingPrecision
    package var attachCommand: String?

    package static let none = LandingPlan(steps: [], precision: .none, attachCommand: nil)

    package var canJump: Bool {
        !steps.isEmpty || attachCommand != nil
    }
}

package enum LandingPlanner {
    // Strict allowlist validators so untrusted env/log values can never inject CLI arguments or URLs.

    package static func isValidTmuxPane(_ s: String) -> Bool {
        guard s.hasPrefix("%"), s.count >= 2, s.count <= 12 else { return false }
        return s.dropFirst().allSatisfy(\.isASCII) && s.dropFirst().allSatisfy(\.isNumber)
    }

    package static func isValidNumericID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 12 && s.allSatisfy(\.isASCII) && s.allSatisfy(\.isNumber)
    }

    package static func isValidKittySocket(_ s: String) -> Bool {
        s.hasPrefix("unix:/") && !s.contains("..") && !s.contains("\n") && s.count <= 200
    }

    package static func isValidWarpURL(_ s: String) -> Bool {
        guard s.hasPrefix("warp://session/") else { return false }
        let uuid = String(s.dropFirst("warp://session/".count))
        return UUID(uuidString: uuid) != nil
    }

    package static func isValidAttachID(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 80 else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    package static func isValidZellijSession(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 80, !s.hasPrefix("-") else { return false }
        return s.allSatisfy { $0.isASCII && !$0.isWhitespace && !$0.isNewline }
    }

    package static func isValidTTY(_ s: String) -> Bool {
        s.hasPrefix("/dev/tty") && s.count <= 32 && !s.contains("..") && !s.contains(" ")
    }

    package static func isValidAbsoluteSocket(_ s: String) -> Bool {
        s.hasPrefix("/") && !s.contains("..") && !s.contains("\n") && s.count <= 240
    }

    /// Normalizes iTerm2's `ITERM_SESSION_ID` (`w0t1p0:<UUID>`) to the `<UUID>` expected by AppleScript `unique id of s`.
    package static func normalizeITermSessionID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }
        let candidate: String
        if let colon = trimmed.lastIndex(of: ":") {
            candidate = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            candidate = trimmed
        }
        guard !candidate.isEmpty,
              candidate.count <= 64,
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        else { return nil }
        return candidate
    }

    /// Captures landing handles from the hook's live environment and process ancestry.
    package static func captureFromEnvironment(
        env: [String: String] = ProcessInfo.processInfo.environment,
        agent: AgentID,
        agentPID: Int32
    ) -> LandingHandle {
        // Claude background sessions (`claude --bg` / agent view) carry CLAUDE_JOB_DIR.
        if agent == .claude, let jobDir = env["CLAUDE_JOB_DIR"], !jobDir.isEmpty {
            let jobID = URL(fileURLWithPath: jobDir).lastPathComponent
            if isValidAttachID(jobID) {
                return LandingHandle(detached: true, attachID: jobID)
            }
        }

        let ownTTY = ProcessMonitor.controllingTTY(of: getpid())
        let agentTTY = agentPID > 0 ? ProcessMonitor.controllingTTY(of: agentPID) : nil
        // Headless service (agentPID == 0) is strictly detached even if the server was launched from a TTY.
        let tty = agentPID > 0 ? (agentTTY ?? ownTTY) : nil
        // Real process ancestry beats inherited `__CFBundleIdentifier` (e.g. `code .` launched from Warp/iTerm2).
        let ancestorBundle = agentPID > 1 ? ProcessMonitor.nearestHostBundleID(startingAt: agentPID) : nil
        let hostBundle = ancestorBundle
            ?? env["__CFBundleIdentifier"].flatMap { $0.isEmpty ? nil : $0 }
            ?? ProcessMonitor.nearestHostBundleID(startingAt: getppid())

        if tty == nil && env["TMUX_PANE"] == nil && env["ZELLIJ_PANE_ID"] == nil
            && env["WEZTERM_PANE"] == nil && env["KITTY_WINDOW_ID"] == nil
        {
            return LandingHandle(detached: true, hostBundleID: hostBundle)
        }

        // These name themselves to what they run. A pane of another terminal in their environment was there when they
        // were opened from it, and is not where this runs.
        let term = env["TERM"] ?? ""
        let resolvedHost = hostBundle.flatMap(HostAppKind.fromBundleID)
            ?? env["TERM_PROGRAM"].flatMap(HostAppKind.fromTermProgram)
        let ownWindow = ["vscode", "zed", "WarpTerminal", "Apple_Terminal", "iTerm.app", "ghostty"].contains(env["TERM_PROGRAM"] ?? "")
            || (resolvedHost?.isEditor ?? false)
        var env = env
        if ownWindow, !term.hasPrefix("screen"), !term.hasPrefix("tmux") { env["TMUX_PANE"] = nil }
        if ownWindow, !term.contains("kitty") { env["KITTY_WINDOW_ID"] = nil }
        if ownWindow, resolvedHost != .wezterm { env["WEZTERM_PANE"] = nil }
        if ownWindow, env["ZELLIJ"] == nil { env["ZELLIJ_PANE_ID"] = nil; env["ZELLIJ_SESSION_NAME"] = nil }
        if let resolvedHost, resolvedHost != .iterm2 { env["ITERM_SESSION_ID"] = nil }
        if let resolvedHost, resolvedHost != .warp { env["WARP_FOCUS_URL"] = nil }

        let tmuxPane = env["TMUX_PANE"].flatMap { isValidTmuxPane($0) ? $0 : nil }
        let tmuxSocket = env["TMUX"]?.split(separator: ",").first.map(String.init)
            .flatMap { isValidAbsoluteSocket($0) ? $0 : nil }
        let zellijPane = env["ZELLIJ_PANE_ID"].flatMap { isValidNumericID($0) ? $0 : nil }
        let zellijSession = env["ZELLIJ_SESSION_NAME"].flatMap { isValidZellijSession($0) ? $0 : nil }
        let weztermPane = env["WEZTERM_PANE"].flatMap { isValidNumericID($0) ? $0 : nil }
        let weztermSocket = env["WEZTERM_UNIX_SOCKET"].flatMap { isValidAbsoluteSocket($0) ? $0 : nil }
        let kittyWindow = env["KITTY_WINDOW_ID"].flatMap { isValidNumericID($0) ? $0 : nil }
        let kittySocket = env["KITTY_LISTEN_ON"].flatMap { isValidKittySocket($0) ? $0 : nil }
        let itermID = env["ITERM_SESSION_ID"].flatMap(normalizeITermSessionID)
        let warpURL = env["WARP_FOCUS_URL"].flatMap { isValidWarpURL($0) ? $0 : nil }
        let termProgram = env["TERM_PROGRAM"].flatMap { $0.isEmpty ? nil : $0 }

        return LandingHandle(
            detached: false,
            tmuxPane: tmuxPane,
            tmuxSocket: tmuxSocket,
            zellijPane: zellijPane,
            zellijSession: zellijSession,
            weztermPane: weztermPane,
            weztermSocket: weztermSocket,
            kittyWindow: kittyWindow,
            kittySocket: kittySocket,
            itermSessionID: itermID,
            warpFocusURL: warpURL,
            tty: tty.flatMap { isValidTTY($0) ? $0 : nil },
            termProgram: termProgram,
            hostBundleID: hostBundle
        )
    }

    /// Pure deterministic landing plan builder.
    package static func plan(
        handle: LandingHandle,
        cwd: String,
        pid: Int32,
        agent: AgentID,
        sessionID: String
    ) -> LandingPlan {
        if let attachID = handle.attachID, isValidAttachID(attachID) {
            return LandingPlan(steps: [], precision: .attach, attachCommand: "claude attach \(attachID)")
        }

        var steps: [LandingStep] = []
        var precision: LandingPrecision = .none

        let hostKind = handle.hostBundleID.flatMap(HostAppKind.fromBundleID)
            ?? handle.termProgram.flatMap(HostAppKind.fromTermProgram)
        // Prefer the exact recorded bundle ID first so we NEVER cold-launch a sibling IDE!
        let preferredBundles: [String] = {
            if let exact = handle.hostBundleID, !exact.isEmpty {
                return [exact]
            }
            return hostKind?.bundleIDs ?? []
        }()

        // 1. Codex Desktop deep link (UUID threads only).
        if agent == .codex && handle.detached && hostKind == .codexApp && UUID(uuidString: sessionID) != nil {
            steps.append(.codexThread(url: "codex://threads/\(sessionID)", bundles: preferredBundles))
            precision = .exact
        }

        if !handle.detached {
            // 2. Multiplexers & native CLI terminals (exact pane/window).
            if let pane = handle.tmuxPane, isValidTmuxPane(pane) {
                let sock = handle.tmuxSocket.flatMap { isValidAbsoluteSocket($0) ? $0 : nil }
                steps.append(.tmux(pane: pane, socket: sock, outerBundles: preferredBundles))
                precision = .exact
            }
            if let pane = handle.zellijPane, isValidNumericID(pane),
               let session = handle.zellijSession, isValidZellijSession(session)
            {
                steps.append(.zellij(pane: pane, session: session, outerBundles: preferredBundles))
                if precision == .none { precision = .exact }
            }
            if let pane = handle.weztermPane, isValidNumericID(pane) {
                let sock = handle.weztermSocket.flatMap { isValidAbsoluteSocket($0) ? $0 : nil }
                steps.append(.wezterm(pane: pane, socket: sock))
                if precision == .none { precision = .exact }
            }
            if let window = handle.kittyWindow, isValidNumericID(window),
               let sock = handle.kittySocket, isValidKittySocket(sock)
            {
                steps.append(.kitty(window: window, socket: sock))
                if precision == .none { precision = .exact }
            }
            if let warpURL = handle.warpFocusURL, isValidWarpURL(warpURL) {
                steps.append(.warpURL(url: warpURL))
                if precision == .none { precision = .exact }
            }
            if let rawIterm = handle.itermSessionID, let itermID = normalizeITermSessionID(rawIterm),
               hostKind == .iterm2 || hostKind == nil
            {
                steps.append(.itermSession(id: itermID))
                if precision == .none { precision = .exact }
            }
            if let tty = handle.tty, isValidTTY(tty) {
                if hostKind == .ghostty {
                    steps.append(.ghosttyTTY(tty: tty))
                } else if hostKind == .terminal || hostKind == .iterm2 || hostKind == nil {
                    steps.append(.terminalOrITermTTY(tty: tty, preferred: hostKind))
                    if precision == .none { precision = .exact }
                }
            }
        }

        // 3. AXUIElement window-title / CWD matching (Ghostty, Warp, Kitty, Alacritty, VS Code, Cursor, Windsurf, Zed, JetBrains)
        //    so we focus the EXISTING workspace/terminal window without spawning duplicate monorepo subfolder windows!
        if !cwd.isEmpty && !preferredBundles.isEmpty {
            let supportsAX = hostKind == .ghostty || hostKind == .warp || hostKind == .kitty || hostKind == .alacritty
                || (hostKind?.isEditor ?? false)
            if supportsAX {
                steps.append(.axWindow(cwd: cwd, bundles: preferredBundles))
                if precision == .none { precision = .window }
            }
        }

        // 4. Editor workspace window fallback (ONLY targets running bundles at execution time!).
        if let hostKind, hostKind.isEditor, !cwd.isEmpty, !preferredBundles.isEmpty {
            steps.append(.editorFolder(cwd: cwd, bundles: preferredBundles))
            if precision == .none { precision = .window }
        }

        // 5. Running app activation fallback.
        if !preferredBundles.isEmpty {
            steps.append(.activateRunningApp(bundles: preferredBundles))
            if precision == .none { precision = .app }
        } else if pid > 1 {
            steps.append(.activateProcessOwner(pid: pid))
            if precision == .none { precision = .app }
        }

        return LandingPlan(steps: steps, precision: precision, attachCommand: nil)
    }
}
