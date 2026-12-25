import AppKit
import Foundation
import PulseKit

package enum LandingOutcome: Equatable, Sendable {
    case exact
    case window
    case appOnly(triedAutomation: Bool)
    case copiedAttach
    case failed
}

/// Executes a pure `LandingPlan` cleanly without ever cold-launching unrunning IDEs
/// or stalling for 45-90 seconds on hung AppleScript calls.
package actor TerminalFocus {
    private static let cliTimeout: Double = 2.0
    private static let appleScriptTimeout: Double = 3.0
    private var inFlight = false

    package init() {}

    package func land(plan: LandingPlan) async -> LandingOutcome {
        if let attach = plan.attachCommand {
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(attach, forType: .string)
            }
            return .copiedAttach
        }
        guard !plan.steps.isEmpty else { return .failed }
        guard !inFlight else { return .exact } // Deduplicate rapid double-clicks.
        inFlight = true
        defer { inFlight = false }

        var triedAutomation = false

        for step in plan.steps {
            switch step {
            case .tmux(let pane, let socket, let outerBundles):
                if await focusTmux(pane: pane, socket: socket, outerBundles: outerBundles) {
                    return .exact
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

            case .editorFolder(let cwd, let bundles):
                // Strictly only open folder in an ALREADY-RUNNING editor bundle (never cold-launch IntelliJ for PyCharm!).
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

    /// Opens a specific changed file from the Diff viewer inside an ALREADY-RUNNING editor/IDE.
    /// Never cold-launches an unrunning IDE (hard invariant).
    package func openFileInRunningEditor(filePath: String, preferredHostBundle: String? = nil) async -> Bool {
        guard FileManager.default.fileExists(atPath: filePath) else { return false }
        var candidates: [String] = []
        if let preferredHostBundle, !preferredHostBundle.isEmpty, Self.editorBundles.contains(preferredHostBundle) {
            candidates.append(preferredHostBundle)
        }
        candidates.append(contentsOf: Self.editorBundles)

        guard let appURL = await runningAppBundleURL(bundleIDs: candidates) else { return false }
        let fileURL = URL(fileURLWithPath: filePath, isDirectory: false)
        return await MainActor.run {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config, completionHandler: nil)
            return true
        }
    }

    private static let editorBundles: [String] = [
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

    private func focusTmux(pane: String, socket: String?, outerBundles: [String]) async -> Bool {
        guard let tmux = resolveBinary(named: "tmux", extraPaths: [
            "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux",
            "/opt/local/bin/tmux", "/nix/var/nix/profiles/default/bin/tmux",
        ]) else { return false }

        var baseArgs: [String] = []
        if let socket { baseArgs += ["-S", socket] }

        // Resolve attached tmux client name + tty so multi-client tmux switches the right client!
        let clientOut = await AsyncProcess.run(
            executableURL: tmux,
            arguments: baseArgs + ["list-clients", "-F", "#{client_name}\t#{client_tty}\t#{client_pid}"],
            timeoutSeconds: Self.cliTimeout
        )
        var clientName: String?
        var clientTTY: String?
        if clientOut.status == 0 {
            for line in clientOut.stdoutString.split(separator: "\n") {
                let parts = line.split(separator: "\t")
                if parts.count >= 2 {
                    clientName = String(parts[0])
                    clientTTY = String(parts[1])
                    break
                }
            }
        }

        var switchArgs = baseArgs
        if let clientName, !clientName.isEmpty {
            switchArgs += ["switch-client", "-c", clientName, "-t", pane, ";", "select-window", "-t", pane, ";", "select-pane", "-t", pane]
        } else {
            switchArgs += ["switch-client", "-t", pane, ";", "select-window", "-t", pane, ";", "select-pane", "-t", pane]
        }
        let switched = await AsyncProcess.run(executableURL: tmux, arguments: switchArgs, timeoutSeconds: Self.cliTimeout)
        guard switched.status == 0 else { return false }

        // Focus outer terminal tab if known (Ghostty / iTerm2 / Terminal), else activate outer bundle.
        if let tty = clientTTY, LandingPlanner.isValidTTY(tty) {
            if outerBundles.contains("com.mitchellh.ghostty") {
                _ = await focusGhostty(tty: tty)
                return true
            }
            if outerBundles.contains("com.googlecode.iterm2") || outerBundles.contains("com.apple.Terminal") {
                _ = await focusTerminalOrITerm(tty: tty, preferred: outerBundles.contains("com.googlecode.iterm2") ? .iterm2 : .terminal)
                return true
            }
        }
        _ = await activateRunningApp(bundles: outerBundles)
        return true
    }

    private func focusZellij(pane: String, session: String, outerBundles: [String]) async -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let zellij = resolveBinary(named: "zellij", extraPaths: [
            "/opt/homebrew/bin/zellij", "/usr/local/bin/zellij",
            "\(home)/.cargo/bin/zellij", "\(home)/.local/bin/zellij",
        ]) else { return false }

        let out = await AsyncProcess.run(
            executableURL: zellij,
            arguments: ["--session", session, "action", "focus-pane-id", pane],
            timeoutSeconds: Self.cliTimeout
        )
        guard out.status == 0 else { return false }
        _ = await activateRunningApp(bundles: outerBundles)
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

    // MARK: - AppleScript Exact Tab/Split Focus (3-Second Timeout, Fixed iTerm2 Split Select)

    private func focusITermSession(_ sessionID: String) async -> Bool {
        guard await isRunning(bundleID: "com.googlecode.iterm2") else { return false }
        let clean = escapeAppleScript(sessionID)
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
        return await runAppleScript(script)
    }

    private func focusGhostty(tty: String) async -> Bool {
        guard await isRunning(bundleID: "com.mitchellh.ghostty") else { return false }
        let clean = escapeAppleScript(tty)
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
        return await runAppleScript(script)
    }

    private func focusTerminalOrITerm(tty: String, preferred: HostAppKind?) async -> Bool {
        let order: [HostAppKind] = preferred == .terminal ? [.terminal, .iterm2] : [.iterm2, .terminal]
        let clean = escapeAppleScript(tty)
        for kind in order {
            if kind == .iterm2, await isRunning(bundleID: "com.googlecode.iterm2") {
                // Includes `select s` so split panes inside an iTerm2 tab are focused properly!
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
                if await runAppleScript(script) { return true }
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
                if await runAppleScript(script) { return true }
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

    // MARK: - Running-Only App & Editor Activation

    private func openURLInRunningApp(_ urlString: String, bundles: [String]) async -> Bool {
        guard let url = URL(string: urlString),
              let appURL = await runningAppBundleURL(bundleIDs: bundles)
        else { return false }
        return await MainActor.run {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config, completionHandler: nil)
            return true
        }
    }

    private func openFolderInRunningEditor(cwd: String, bundles: [String]) async -> Bool {
        guard let appURL = await runningAppBundleURL(bundleIDs: bundles) else { return false }
        let folderURL = URL(fileURLWithPath: cwd, isDirectory: true)
        return await MainActor.run {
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
                    return app.activate(options: [])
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
        await MainActor.run {
            for bid in bundleIDs {
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first,
                   let url = app.bundleURL
                {
                    return url
                }
            }
            return nil
        }
    }

    private func resolveBinary(named: String, extraPaths: [String]) -> URL? {
        for path in extraPaths where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private func escapeAppleScript(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
