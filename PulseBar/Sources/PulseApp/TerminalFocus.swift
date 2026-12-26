import AppKit
import ApplicationServices
import Darwin
import Foundation
import PulseKit

package enum LandingOutcome: Equatable, Sendable {
    case exact
    case window
    case appOnly(triedAutomation: Bool)
    case copiedAttach
    case busy
    case failed
}

package enum BridgeCapability: Equatable, Sendable {
    case tmux(pane: String, socket: String?)
    case wezterm(pane: String, socket: String?)
    case kitty(window: String, socket: String)
    case iterm2(sessionID: String)
    case unsupported

    package var isSupported: Bool {
        if case .unsupported = self { return false }
        return true
    }

    package var label: String {
        switch self {
        case .tmux: return "tmux"
        case .wezterm: return "WezTerm"
        case .kitty: return "Kitty"
        case .iterm2: return "iTerm2"
        case .unsupported: return ""
        }
    }
}

package enum BridgeError: Error, LocalizedError, Sendable {
    case unsupported
    case binaryNotFound(String)
    case commandFailed(String)

    package var errorDescription: String? {
        switch self {
        case .unsupported: return "Terminal bridge unavailable for this host"
        case .binaryNotFound(let name): return "\(name) CLI not found"
        case .commandFailed(let detail): return detail.isEmpty ? "Terminal command failed" : detail
        }
    }
}

/// Executes a pure `LandingPlan` cleanly without ever cold-launching unrunning IDEs
/// or stalling on hung AppleScript calls.
package actor TerminalFocus {
    private static let cliTimeout: Double = 2.0
    private static let appleScriptTimeout: Double = 3.0
    private var inFlight = false

    package init() {}

    package static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    package func land(plan: LandingPlan) async -> LandingOutcome {
        if let attach = plan.attachCommand {
            await copyToPasteboard(attach)
            return .copiedAttach
        }
        guard !plan.steps.isEmpty else { return .failed }
        guard !inFlight else { return .busy }
        inFlight = true
        defer { inFlight = false }

        var triedAutomation = false

        for step in plan.steps {
            switch step {
            case .tmux(let pane, let socket, let outerBundles):
                switch await focusTmux(pane: pane, socket: socket, outerBundles: outerBundles) {
                case .exact:
                    return .exact
                case .copiedAttach(let cmd):
                    await copyToPasteboard(cmd)
                    return .copiedAttach
                case .failed:
                    break
                }

            case .zellij(let pane, let session, let outerBundles):
                if await focusZellij(pane: pane, session: session, outerBundles: outerBundles) {
                    return .exact
                }

            case .wezterm(let pane, let socket):
                if await focusWezTerm(pane: pane, socket: socket) {
                    return .exact
                }

            case .kitty(let window, let socket):
                if await focusKitty(window: window, socket: socket) {
                    return .exact
                }

            case .warpURL(let urlString):
                if await openWarpURL(urlString) {
                    return .exact
                }

            case .itermSession(let sessionID):
                triedAutomation = true
                if await focusITermSession(sessionID) {
                    return .exact
                }

            case .ghosttyTTY(let tty):
                triedAutomation = true
                if await focusGhostty(tty: tty) {
                    return .exact
                }

            case .terminalOrITermTTY(let tty, let preferred):
                triedAutomation = true
                if await focusTerminalOrITerm(tty: tty, preferred: preferred) {
                    return .exact
                }

            case .codexThread(let urlString, let bundles):
                if await openURLInRunningApp(urlString, bundles: bundles) {
                    return .exact
                }

            case .axWindow(let cwd, let bundles):
                if await focusWindowByAX(cwd: cwd, bundles: bundles) {
                    return .window
                }

            case .editorFolder(let cwd, let bundles):
                if await openFolderInRunningEditor(cwd: cwd, bundles: bundles) {
                    return .window
                }

            case .activateRunningApp(let bundles):
                if await activateRunningApp(bundles: bundles) {
                    return .appOnly(triedAutomation: triedAutomation)
                }

            case .activateProcessOwner(let pid):
                if await activateProcessOwner(pid: pid) {
                    return .appOnly(triedAutomation: triedAutomation)
                }
            }
        }
        return .failed
    }

    /// Opens a specific changed file (optionally at an exact line number) inside an ALREADY-RUNNING editor/IDE.
    /// Never cold-launches an unrunning IDE (hard invariant).
    package func openFileInRunningEditor(
        filePath: String,
        line: Int? = nil,
        preferredHostBundle: String? = nil,
        settingsPreferredBundle: String? = nil
    ) async -> Bool {
        guard FileManager.default.fileExists(atPath: filePath) else { return false }
        var candidates: [String] = []
        if let settingsPreferredBundle, !settingsPreferredBundle.isEmpty {
            candidates.append(settingsPreferredBundle)
        }
        if let preferredHostBundle, !preferredHostBundle.isEmpty, Self.editorBundles.contains(preferredHostBundle) {
            if !candidates.contains(preferredHostBundle) {
                candidates.append(preferredHostBundle)
            }
        }
        for bid in Self.editorBundles where !candidates.contains(bid) {
            candidates.append(bid)
        }

        guard let (bundleID, appURL) = await runningAppInfo(bundleIDs: candidates) else { return false }

        // If we have a line number, try the running editor's bundled CLI for exact file:line jump.
        if let line, line > 0 {
            let target = "\(filePath):\(line)"
            let cliSpec: (relativePath: String, args: [String])?
            switch bundleID {
            case "com.todesktop.230313mzl4w4u92":
                cliSpec = ("Contents/Resources/app/bin/cursor", ["-r", "-g", target])
            case "com.microsoft.VSCode":
                cliSpec = ("Contents/Resources/app/bin/code", ["-r", "-g", target])
            case "com.microsoft.VSCodeInsiders":
                cliSpec = ("Contents/Resources/app/bin/code-insiders", ["-r", "-g", target])
            case "com.exafunction.windsurf":
                cliSpec = ("Contents/Resources/app/bin/windsurf", ["-r", "-g", target])
            case "dev.zed.Zed":
                cliSpec = ("Contents/MacOS/cli", [target])
            case "com.sublimetext.4":
                cliSpec = ("Contents/SharedSupport/bin/subl", [target])
            default:
                cliSpec = nil
            }
            if let cliSpec {
                let cliURL = appURL.appendingPathComponent(cliSpec.relativePath)
                if FileManager.default.isExecutableFile(atPath: cliURL.path) {
                    let out = await AsyncProcess.run(
                        executableURL: cliURL,
                        arguments: cliSpec.args,
                        timeoutSeconds: Self.cliTimeout
                    )
                    if out.status == 0 {
                        _ = await activateRunningApp(bundles: [bundleID])
                        return true
                    }
                }
            }
        }

        let fileURL = URL(fileURLWithPath: filePath, isDirectory: false)
        return await MainActor.run {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                NSApp.yieldActivation(to: running)
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config, completionHandler: nil)
            return true
        }
    }

    package static let editorBundles: [String] = [
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.exafunction.windsurf",
        "dev.zed.Zed",
        "com.apple.dt.Xcode",
        "com.jetbrains.fleet",
        "com.jetbrains.intellij",
        "com.jetbrains.pycharm",
        "com.jetbrains.WebStorm",
        "com.jetbrains.goland",
        "com.jetbrains.CLion",
        "com.jetbrains.rustrover",
        "com.panic.Nova",
        "com.sublimetext.4",
    ]

    // MARK: - Multiplexers & CLI Terminals

    private enum TmuxFocusResult {
        case exact
        case copiedAttach(String)
        case failed
    }

    private func focusTmux(pane: String, socket: String?, outerBundles: [String]) async -> TmuxFocusResult {
        guard let tmux = Self.resolveBinary(named: "tmux", extraPaths: [
            "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux",
            "/opt/local/bin/tmux", "/nix/var/nix/profiles/default/bin/tmux",
        ]) else { return .failed }

        var baseArgs: [String] = []
        if let socket { baseArgs += ["-S", socket] }

        // Resolve the target pane's tmux session name.
        let targetSessionOut = await AsyncProcess.run(
            executableURL: tmux,
            arguments: baseArgs + ["display-message", "-p", "-t", pane, "#{session_name}"],
            timeoutSeconds: Self.cliTimeout
        )
        guard targetSessionOut.status == 0 else { return .failed }
        let targetSession = targetSessionOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

        // List all attached clients with session + activity timestamp so multi-client tmux picks the right client.
        let clientOut = await AsyncProcess.run(
            executableURL: tmux,
            arguments: baseArgs + ["list-clients", "-F", "#{client_name}\t#{client_tty}\t#{client_pid}\t#{session_name}\t#{client_activity}"],
            timeoutSeconds: Self.cliTimeout
        )
        struct TmuxClient {
            let name: String
            let tty: String
            let pid: Int32
            let session: String
            let activity: Int64
        }
        var clients: [TmuxClient] = []
        if clientOut.status == 0 {
            for line in clientOut.stdoutString.split(separator: "\n") {
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
                if parts.count >= 5 {
                    clients.append(TmuxClient(
                        name: String(parts[0]),
                        tty: String(parts[1]),
                        pid: Int32(parts[2]) ?? 0,
                        session: String(parts[3]),
                        activity: Int64(parts[4]) ?? 0
                    ))
                }
            }
        }

        // Detached tmux session: copy attach command instead of failing silently.
        if clients.isEmpty {
            let attach = socket != nil
                ? "tmux -S \(JSONPatcher.shellQuote(socket!)) attach -t \(JSONPatcher.shellQuote(targetSession.isEmpty ? pane : targetSession))"
                : "tmux attach -t \(JSONPatcher.shellQuote(targetSession.isEmpty ? pane : targetSession))"
            return .copiedAttach(attach)
        }

        let chosen = clients
            .filter { !targetSession.isEmpty && $0.session == targetSession }
            .max(by: { $0.activity < $1.activity })
            ?? clients.max(by: { $0.activity < $1.activity })

        var switchArgs = baseArgs
        if let chosen, !chosen.name.isEmpty {
            switchArgs += ["switch-client", "-c", chosen.name, "-t", pane, ";", "select-window", "-t", pane, ";", "select-pane", "-t", pane]
        } else {
            switchArgs += ["switch-client", "-t", pane, ";", "select-window", "-t", pane, ";", "select-pane", "-t", pane]
        }
        let switched = await AsyncProcess.run(executableURL: tmux, arguments: switchArgs, timeoutSeconds: Self.cliTimeout)
        guard switched.status == 0 else { return .failed }

        // Resolve the real outer terminal bundle by walking the attached client's PID ancestry first.
        var resolvedOuter = outerBundles
        if let chosen, chosen.pid > 1, let ownerBundle = ProcessMonitor.nearestHostBundleID(startingAt: chosen.pid) {
            if !resolvedOuter.contains(ownerBundle) {
                resolvedOuter.insert(ownerBundle, at: 0)
            }
        }

        if let tty = chosen?.tty, LandingPlanner.isValidTTY(tty) {
            if resolvedOuter.contains("com.mitchellh.ghostty") {
                _ = await focusGhostty(tty: tty)
                return .exact
            }
            if resolvedOuter.contains("com.googlecode.iterm2") || resolvedOuter.contains("com.apple.Terminal") {
                _ = await focusTerminalOrITerm(tty: tty, preferred: resolvedOuter.contains("com.googlecode.iterm2") ? .iterm2 : .terminal)
                return .exact
            }
        }
        _ = await activateRunningApp(bundles: resolvedOuter)
        return .exact
    }

    private func focusZellij(pane: String, session: String, outerBundles: [String]) async -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let zellij = Self.resolveBinary(named: "zellij", extraPaths: [
            "/opt/homebrew/bin/zellij", "/usr/local/bin/zellij",
            "\(home)/.cargo/bin/zellij", "\(home)/.local/bin/zellij",
        ]) else { return false }

        let out = await AsyncProcess.run(
            executableURL: zellij,
            arguments: ["--session", session, "action", "focus-pane-id", pane],
            timeoutSeconds: Self.cliTimeout
        )
        guard out.status == 0 else { return false }
        if !outerBundles.isEmpty {
            _ = await activateRunningApp(bundles: outerBundles)
        }
        return true
    }

    private func focusWezTerm(pane: String, socket: String?) async -> Bool {
        guard let appURL = await runningAppBundleURL(bundleIDs: HostAppKind.wezterm.bundleIDs) else { return false }
        let cli = appURL.appendingPathComponent("Contents/MacOS/wezterm")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { return false }
        var env = ProcessInfo.processInfo.environment
        if let socket { env["WEZTERM_UNIX_SOCKET"] = socket }
        let out = await AsyncProcess.run(
            executableURL: cli,
            arguments: ["cli", "--no-auto-start", "activate-pane", "--pane-id", pane],
            environment: env,
            timeoutSeconds: Self.cliTimeout
        )
        guard out.status == 0 else { return false }
        _ = await activateRunningApp(bundles: HostAppKind.wezterm.bundleIDs)
        return true
    }

    private func focusKitty(window: String, socket: String) async -> Bool {
        guard let appURL = await runningAppBundleURL(bundleIDs: HostAppKind.kitty.bundleIDs) else { return false }
        let kitten = appURL.appendingPathComponent("Contents/MacOS/kitten")
        let kitty = appURL.appendingPathComponent("Contents/MacOS/kitty")
        let cli = FileManager.default.isExecutableFile(atPath: kitten.path) ? kitten : kitty
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { return false }
        let out = await AsyncProcess.run(
            executableURL: cli,
            arguments: ["@", "--to", socket, "focus-window", "--match", "id:\(window)"],
            timeoutSeconds: Self.cliTimeout
        )
        guard out.status == 0 else { return false }
        _ = await activateRunningApp(bundles: HostAppKind.kitty.bundleIDs)
        return true
    }

    private func openWarpURL(_ urlString: String) async -> Bool {
        await openURLInRunningApp(urlString, bundles: HostAppKind.warp.bundleIDs)
    }

    // MARK: - Accessibility Window Raise (Ghostty, Warp, Alacritty, VS Code, Cursor, Zed, JetBrains)

    private func focusWindowByAX(cwd: String, bundles: [String]) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let folderName = (cwd as NSString).lastPathComponent.lowercased()
        let normalizedCwd = URL(fileURLWithPath: cwd).standardizedFileURL.path.lowercased()
        guard !folderName.isEmpty else { return false }

        return await MainActor.run {
            for bid in bundles {
                for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                    let appElem = AXUIElementCreateApplication(app.processIdentifier)
                    var windowsRef: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(appElem, "AXWindows" as CFString, &windowsRef) == .success,
                          let windows = windowsRef as? [AXUIElement]
                    else { continue }

                    var bestWindow: AXUIElement?
                    var bestScore = 0
                    for win in windows {
                        var score = 0
                        var docRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(win, "AXDocument" as CFString, &docRef) == .success,
                           let docStr = docRef as? String
                        {
                            let docPath = (URL(string: docStr)?.path ?? docStr).lowercased()
                            if docPath == normalizedCwd || docPath.hasPrefix(normalizedCwd + "/") || normalizedCwd.hasPrefix(docPath + "/") {
                                score = max(score, 100)
                            }
                        }
                        var titleRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(win, "AXTitle" as CFString, &titleRef) == .success,
                           let title = (titleRef as? String)?.lowercased()
                        {
                            if title.contains(normalizedCwd) {
                                score = max(score, 90)
                            } else if title == folderName || title.contains("— \(folderName)") || title.contains("- \(folderName)") || title.hasPrefix("\(folderName) ") || title.hasSuffix("/\(folderName)") || title.contains(folderName) {
                                score = max(score, 50)
                            }
                        }
                        if score > bestScore {
                            bestScore = score
                            bestWindow = win
                        }
                    }

                    if let target = bestWindow {
                        _ = AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
                        _ = AXUIElementPerformAction(target, "AXRaise" as CFString)
                        NSApp.yieldActivation(to: app)
                        _ = app.activate()
                        return true
                    }
                }
            }
            return false
        }
    }

    // MARK: - AppleScript Exact Tab/Split Focus

    private func focusITermSession(_ sessionID: String) async -> Bool {
        guard await isRunning(bundleID: "com.googlecode.iterm2") else { return false }
        let normalized = LandingPlanner.normalizeITermSessionID(sessionID) ?? sessionID
        let clean = Self.escapeAppleScript(normalized)
        let script = """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if (unique id of s) is "\(clean)" then
                                select t
                                select s
                                set index of w to 1
                                activate
                                return "ok"
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            return "miss"
            """
        if await runAppleScript(script) {
            _ = await activateRunningApp(bundles: ["com.googlecode.iterm2"])
            return true
        }
        return false
    }

    private func focusGhostty(tty: String) async -> Bool {
        guard await isRunning(bundleID: "com.mitchellh.ghostty") else { return false }
        let clean = Self.escapeAppleScript(tty)
        let script = """
            tell application id "com.mitchellh.ghostty"
                try
                    repeat with t in terminals
                        if (tty of t) is "\(clean)" then
                            focus t
                            activate
                            return "ok"
                        end if
                    end repeat
                end try
            end tell
            return "miss"
            """
        if await runAppleScript(script) {
            _ = await activateRunningApp(bundles: ["com.mitchellh.ghostty"])
            return true
        }
        return false
    }

    private func focusTerminalOrITerm(tty: String, preferred: HostAppKind?) async -> Bool {
        let order: [HostAppKind] = preferred == .terminal ? [.terminal, .iterm2] : [.iterm2, .terminal]
        let clean = Self.escapeAppleScript(tty)
        for kind in order {
            if kind == .iterm2, await isRunning(bundleID: "com.googlecode.iterm2") {
                let script = """
                    tell application id "com.googlecode.iterm2"
                        repeat with w in windows
                            repeat with t in tabs of w
                                repeat with s in sessions of t
                                    if (tty of s) is "\(clean)" then
                                        select t
                                        select s
                                        set index of w to 1
                                        activate
                                        return "ok"
                                    end if
                                end repeat
                            end repeat
                        end repeat
                    end tell
                    return "miss"
                    """
                if await runAppleScript(script) {
                    _ = await activateRunningApp(bundles: ["com.googlecode.iterm2"])
                    return true
                }
            }
            if kind == .terminal, await isRunning(bundleID: "com.apple.Terminal") {
                let script = """
                    tell application id "com.apple.Terminal"
                        repeat with w in windows
                            repeat with t in tabs of w
                                if (tty of t) is "\(clean)" then
                                    set selected of t to true
                                    set index of w to 1
                                    activate
                                    return "ok"
                                end if
                            end repeat
                        end repeat
                    end tell
                    return "miss"
                    """
                if await runAppleScript(script) {
                    _ = await activateRunningApp(bundles: ["com.apple.Terminal"])
                    return true
                }
            }
        }
        return false
    }

    private func runAppleScript(_ source: String) async -> Bool {
        let out = await AsyncProcess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: ["-e", source],
            timeoutSeconds: Self.appleScriptTimeout
        )
        return out.status == 0 && out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    // MARK: - Running-Only App & Editor Activation (macOS 26 yieldActivation)

    private func openURLInRunningApp(_ urlString: String, bundles: [String]) async -> Bool {
        guard let url = URL(string: urlString),
              let (bundleID, appURL) = await runningAppInfo(bundleIDs: bundles)
        else { return false }
        return await MainActor.run {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                NSApp.yieldActivation(to: running)
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config, completionHandler: nil)
            return true
        }
    }

    private func openFolderInRunningEditor(cwd: String, bundles: [String]) async -> Bool {
        guard let (bundleID, appURL) = await runningAppInfo(bundleIDs: bundles) else { return false }
        let folderURL = URL(fileURLWithPath: cwd, isDirectory: true)
        return await MainActor.run {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                NSApp.yieldActivation(to: running)
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([folderURL], withApplicationAt: appURL, configuration: config, completionHandler: nil)
            return true
        }
    }

    private func activateRunningApp(bundles: [String]) async -> Bool {
        await MainActor.run {
            for bid in bundles {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                    NSApp.yieldActivation(to: app)
                    return app.activate()
                }
            }
            return false
        }
    }

    private func activateProcessOwner(pid: Int32) async -> Bool {
        guard let bid = ProcessMonitor.nearestHostBundleID(startingAt: pid) else { return false }
        return await activateRunningApp(bundles: [bid])
    }

    private func isRunning(bundleID: String) async -> Bool {
        await MainActor.run {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }
    }

    private func runningAppBundleURL(bundleIDs: [String]) async -> URL? {
        await runningAppInfo(bundleIDs: bundleIDs)?.1
    }

    private func runningAppInfo(bundleIDs: [String]) async -> (String, URL)? {
        await MainActor.run {
            for bid in bundleIDs {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first,
                   let url = app.bundleURL
                {
                    return (bid, url)
                }
            }
            return nil
        }
    }

    private func copyToPasteboard(_ text: String) async {
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    package static func resolveBinary(named: String, extraPaths: [String]) -> URL? {
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/\(named)"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        for path in extraPaths where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    package static func escapeAppleScript(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}

// MARK: - Opt-In Terminal Control Bridge (Live Peek, Follow-Up Send, Interrupt, Worktree Launch)

package actor TerminalBridge {
    private static let cliTimeout: Double = 2.5

    package init() {}

    package static func capability(for landing: LandingHandle) -> BridgeCapability {
        if let pane = landing.tmuxPane, LandingPlanner.isValidTmuxPane(pane) {
            return .tmux(pane: pane, socket: landing.tmuxSocket)
        }
        if let pane = landing.weztermPane, LandingPlanner.isValidNumericID(pane) {
            return .wezterm(pane: pane, socket: landing.weztermSocket)
        }
        if let win = landing.kittyWindow, LandingPlanner.isValidNumericID(win),
           let socket = landing.kittySocket, !socket.isEmpty
        {
            return .kitty(window: win, socket: socket)
        }
        if let sid = landing.itermSessionID, let normalized = LandingPlanner.normalizeITermSessionID(sid) {
            return .iterm2(sessionID: normalized)
        }
        return .unsupported
    }

    /// Captures the last `lines` lines of live terminal output for supported hosts (tmux, WezTerm, Kitty, iTerm2).
    package func captureOutput(landing: LandingHandle, lines: Int = 45) async -> Result<String, BridgeError> {
        let cap = Self.capability(for: landing)
        switch cap {
        case .tmux(let pane, let socket):
            guard let tmux = TerminalFocus.resolveBinary(named: "tmux", extraPaths: [
                "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/nix/var/nix/profiles/default/bin/tmux",
            ]) else { return .failure(.binaryNotFound("tmux")) }
            var args: [String] = []
            if let socket { args += ["-S", socket] }
            args += ["capture-pane", "-p", "-J", "-S", "-\(max(10, lines))", "-t", pane]
            let out = await AsyncProcess.run(executableURL: tmux, arguments: args, timeoutSeconds: Self.cliTimeout)
            guard out.status == 0 else {
                return .failure(.commandFailed(out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            return .success(trimTrailingBlankLines(out.stdoutString))

        case .wezterm(let pane, let socket):
            guard let cli = await runningAppBinary(bundles: HostAppKind.wezterm.bundleIDs, relative: "Contents/MacOS/wezterm")
            else { return .failure(.binaryNotFound("wezterm")) }
            var env = ProcessInfo.processInfo.environment
            if let socket { env["WEZTERM_UNIX_SOCKET"] = socket }
            let out = await AsyncProcess.run(
                executableURL: cli,
                arguments: ["cli", "--no-auto-start", "get-text", "--pane-id", pane, "--start-line", "-\(max(10, lines))"],
                environment: env,
                timeoutSeconds: Self.cliTimeout
            )
            guard out.status == 0 else {
                return .failure(.commandFailed(out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            return .success(trimTrailingBlankLines(out.stdoutString))

        case .kitty(let window, let socket):
            guard let cli = await runningKittyCLI() else { return .failure(.binaryNotFound("kitty")) }
            let out = await AsyncProcess.run(
                executableURL: cli,
                arguments: ["@", "--to", socket, "get-text", "--match", "id:\(window)", "--extent=screen"],
                timeoutSeconds: Self.cliTimeout
            )
            guard out.status == 0 else {
                return .failure(.commandFailed(out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            let tail = out.stdoutString.split(separator: "\n", omittingEmptySubsequences: false).suffix(max(10, lines)).joined(separator: "\n")
            return .success(trimTrailingBlankLines(tail))

        case .iterm2(let sessionID):
            let clean = TerminalFocus.escapeAppleScript(sessionID)
            let script = """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if (unique id of s) is "\(clean)" then
                                    return contents of s
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                return ""
                """
            let out = await AsyncProcess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/osascript"),
                arguments: ["-e", script],
                timeoutSeconds: 3.0
            )
            guard out.status == 0 else {
                return .failure(.commandFailed(out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            let allLines = out.stdoutString.split(separator: "\n", omittingEmptySubsequences: false)
            let trimmed = trimTrailingBlankLines(allLines.suffix(max(10, lines)).joined(separator: "\n"))
            return .success(trimmed)

        case .unsupported:
            return .failure(.unsupported)
        }
    }

    /// Sends a follow-up prompt directly to the live terminal pane/session.
    package func sendInput(_ rawText: String, landing: LandingHandle, pressEnter: Bool = true) async -> Result<Void, BridgeError> {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .success(()) }
        let singleLine = text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")

        switch Self.capability(for: landing) {
        case .tmux(let pane, let socket):
            guard let tmux = TerminalFocus.resolveBinary(named: "tmux", extraPaths: [
                "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/nix/var/nix/profiles/default/bin/tmux",
            ]) else { return .failure(.binaryNotFound("tmux")) }
            var baseArgs: [String] = []
            if let socket { baseArgs += ["-S", socket] }
            let sendOut = await AsyncProcess.run(
                executableURL: tmux,
                arguments: baseArgs + ["send-keys", "-t", pane, "-l", "--", singleLine],
                timeoutSeconds: Self.cliTimeout
            )
            guard sendOut.status == 0 else {
                return .failure(.commandFailed(sendOut.stderrString))
            }
            if pressEnter {
                let enterOut = await AsyncProcess.run(
                    executableURL: tmux,
                    arguments: baseArgs + ["send-keys", "-t", pane, "Enter"],
                    timeoutSeconds: Self.cliTimeout
                )
                guard enterOut.status == 0 else { return .failure(.commandFailed(enterOut.stderrString)) }
            }
            return .success(())

        case .wezterm(let pane, let socket):
            guard let cli = await runningAppBinary(bundles: HostAppKind.wezterm.bundleIDs, relative: "Contents/MacOS/wezterm")
            else { return .failure(.binaryNotFound("wezterm")) }
            var env = ProcessInfo.processInfo.environment
            if let socket { env["WEZTERM_UNIX_SOCKET"] = socket }
            let payload = pressEnter ? singleLine + "\r" : singleLine
            let out = await AsyncProcess.run(
                executableURL: cli,
                arguments: ["cli", "--no-auto-start", "send-text", "--pane-id", pane, "--no-paste", "--", payload],
                environment: env,
                timeoutSeconds: Self.cliTimeout
            )
            guard out.status == 0 else { return .failure(.commandFailed(out.stderrString)) }
            return .success(())

        case .kitty(let window, let socket):
            guard let cli = await runningKittyCLI() else { return .failure(.binaryNotFound("kitty")) }
            let payload = pressEnter ? singleLine + "\r" : singleLine
            let out = await AsyncProcess.run(
                executableURL: cli,
                arguments: ["@", "--to", socket, "send-text", "--match", "id:\(window)", "--", payload],
                timeoutSeconds: Self.cliTimeout
            )
            guard out.status == 0 else { return .failure(.commandFailed(out.stderrString)) }
            return .success(())

        case .iterm2(let sessionID):
            let cleanID = TerminalFocus.escapeAppleScript(sessionID)
            let cleanText = TerminalFocus.escapeAppleScript(singleLine)
            let newlineClause = pressEnter ? "" : " newline no"
            let script = """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if (unique id of s) is "\(cleanID)" then
                                    tell s to write text "\(cleanText)"\(newlineClause)
                                    return "ok"
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                return "miss"
                """
            let out = await AsyncProcess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/osascript"),
                arguments: ["-e", script],
                timeoutSeconds: 3.0
            )
            guard out.status == 0 && out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" else {
                return .failure(.commandFailed(out.stderrString))
            }
            return .success(())

        case .unsupported:
            return .failure(.unsupported)
        }
    }

    /// Sends Ctrl-C (`\x03`) to the live terminal pane or `SIGINT` to the agent process.
    package func interrupt(landing: LandingHandle, pid: Int32) async -> Result<Void, BridgeError> {
        switch Self.capability(for: landing) {
        case .tmux(let pane, let socket):
            guard let tmux = TerminalFocus.resolveBinary(named: "tmux", extraPaths: [
                "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/nix/var/nix/profiles/default/bin/tmux",
            ]) else { return fallbackSIGINT(pid: pid) }
            var args: [String] = []
            if let socket { args += ["-S", socket] }
            args += ["send-keys", "-t", pane, "C-c"]
            let out = await AsyncProcess.run(executableURL: tmux, arguments: args, timeoutSeconds: Self.cliTimeout)
            return out.status == 0 ? .success(()) : fallbackSIGINT(pid: pid)

        case .wezterm(let pane, let socket):
            guard let cli = await runningAppBinary(bundles: HostAppKind.wezterm.bundleIDs, relative: "Contents/MacOS/wezterm")
            else { return fallbackSIGINT(pid: pid) }
            var env = ProcessInfo.processInfo.environment
            if let socket { env["WEZTERM_UNIX_SOCKET"] = socket }
            let out = await AsyncProcess.run(
                executableURL: cli,
                arguments: ["cli", "--no-auto-start", "send-text", "--pane-id", pane, "--no-paste", "--", "\u{03}"],
                environment: env,
                timeoutSeconds: Self.cliTimeout
            )
            return out.status == 0 ? .success(()) : fallbackSIGINT(pid: pid)

        case .kitty(let window, let socket):
            guard let cli = await runningKittyCLI() else { return fallbackSIGINT(pid: pid) }
            let out = await AsyncProcess.run(
                executableURL: cli,
                arguments: ["@", "--to", socket, "send-text", "--match", "id:\(window)", "--", "\u{03}"],
                timeoutSeconds: Self.cliTimeout
            )
            return out.status == 0 ? .success(()) : fallbackSIGINT(pid: pid)

        case .iterm2(let sessionID):
            let cleanID = TerminalFocus.escapeAppleScript(sessionID)
            let script = """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if (unique id of s) is "\(cleanID)" then
                                    tell s to write text (ASCII character 3) newline no
                                    return "ok"
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                return "miss"
                """
            let out = await AsyncProcess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/osascript"),
                arguments: ["-e", script],
                timeoutSeconds: 3.0
            )
            return out.status == 0 ? .success(()) : fallbackSIGINT(pid: pid)

        case .unsupported:
            return fallbackSIGINT(pid: pid)
        }
    }

    /// Opens a running terminal (iTerm2, WezTerm, Kitty, or Terminal.app) inside a newly created Git worktree
    /// and starts the chosen CLI agent. Never cold-launches an unrunning IDE.
    package func launchAgentInWorktree(worktreePath: String, agent: AgentID) async -> Result<Void, BridgeError> {
        let launchCmd: String
        switch agent {
        case .claude: launchCmd = "claude"
        case .codex: launchCmd = "codex"
        case .opencode: launchCmd = "opencode"
        case .pi: launchCmd = "pi"
        case .copilot: launchCmd = "copilot"
        case .droid: launchCmd = "droid"
        case .qwen: launchCmd = "qwen"
        case .cursor: launchCmd = "cursor-agent"
        }
        let cdAndRun = "cd \(JSONPatcher.shellQuote(worktreePath)) && \(launchCmd)"

        // Prefer already-running iTerm2 -> WezTerm -> Terminal.app.
        let runningITerm = await MainActor.run { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.googlecode.iterm2").isEmpty }
        if runningITerm {
            let escaped = TerminalFocus.escapeAppleScript(cdAndRun)
            let script = """
                tell application id "com.googlecode.iterm2"
                    activate
                    if (count of windows) > 0 then
                        tell current window
                            create tab with default profile command "\(escaped)"
                        end tell
                    else
                        create window with default profile command "\(escaped)"
                    end if
                end tell
                return "ok"
                """
            let out = await AsyncProcess.run(executableURL: URL(fileURLWithPath: "/usr/bin/osascript"), arguments: ["-e", script], timeoutSeconds: 3.0)
            if out.status == 0 { return .success(()) }
        }

        if let wezterm = await runningAppBinary(bundles: HostAppKind.wezterm.bundleIDs, relative: "Contents/MacOS/wezterm") {
            let out = await AsyncProcess.run(
                executableURL: wezterm,
                arguments: ["cli", "--no-auto-start", "spawn", "--cwd", worktreePath, "--", "/bin/zsh", "-lc", launchCmd],
                timeoutSeconds: Self.cliTimeout
            )
            if out.status == 0 {
                await MainActor.run {
                    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.github.wez.wezterm").first {
                        NSApp.yieldActivation(to: app)
                        _ = app.activate()
                    }
                }
                return .success(())
            }
        }

        // Fallback to Apple Terminal.app (always present on macOS).
        let escaped = TerminalFocus.escapeAppleScript(cdAndRun)
        let termScript = """
            tell application id "com.apple.Terminal"
                activate
                do script "\(escaped)"
            end tell
            return "ok"
            """
        let out = await AsyncProcess.run(executableURL: URL(fileURLWithPath: "/usr/bin/osascript"), arguments: ["-e", termScript], timeoutSeconds: 3.0)
        return out.status == 0 ? .success(()) : .failure(.commandFailed(out.stderrString))
    }

    // MARK: - Private Helpers

    private func fallbackSIGINT(pid: Int32) -> Result<Void, BridgeError> {
        guard pid > 1 else { return .failure(.unsupported) }
        if Darwin.kill(pid, SIGINT) == 0 {
            return .success(())
        }
        return .failure(.commandFailed("SIGINT failed (errno \(errno))"))
    }

    private func runningAppBinary(bundles: [String], relative: String) async -> URL? {
        await MainActor.run {
            for bid in bundles {
                if let url = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.bundleURL {
                    let bin = url.appendingPathComponent(relative)
                    if FileManager.default.isExecutableFile(atPath: bin.path) {
                        return bin
                    }
                }
            }
            return nil
        }
    }

    private func runningKittyCLI() async -> URL? {
        if let kitten = await runningAppBinary(bundles: HostAppKind.kitty.bundleIDs, relative: "Contents/MacOS/kitten") {
            return kitten
        }
        return await runningAppBinary(bundles: HostAppKind.kitty.bundleIDs, relative: "Contents/MacOS/kitty")
    }

    private func trimTrailingBlankLines(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }
}
