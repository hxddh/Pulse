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

    /// Asks the system for Accessibility: that also puts Pulse in the list where it is turned on.
    package static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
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
                case .appOnly:
                    return .appOnly(triedAutomation: false)
                case .failed:
                    break
                }

            case .zellij(let pane, let session, let outerBundles):
                // Its pane is chosen; which of the terminal's windows shows it is not known.
                if await focusZellij(pane: pane, session: session, outerBundles: outerBundles) {
                    return .appOnly(triedAutomation: false)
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

            case .ghosttyTTY:
                // Ghostty 1.3+ does not expose `tty` via AppleScript; fall through cleanly to AX window matching
                // without falsely setting `triedAutomation = true` and blaming missing Automation permissions.
                break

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
                let isEditor = bundles.contains { HostAppKind.fromBundleID($0)?.isEditor == true }
                switch await focusWindowByAX(cwd: cwd, bundles: bundles) {
                case .one:
                    // Focusing an editor workspace window does not prove the terminal panel or right tab is visible.
                    return isEditor ? .appOnly(triedAutomation: false) : .window
                case .oneOfSeveral:
                    return .appOnly(triedAutomation: false)
                case .none:
                    break
                }

            case .editorFolder(let cwd, let bundles):
                // The editor is in front with the folder; which of its terminals, nobody knows. A folder below the one
                // it has open would come up in a window of its own.
                if FileManager.default.fileExists(atPath: cwd + "/.git"), await openFolderInRunningEditor(cwd: cwd, bundles: bundles) {
                    return .appOnly(triedAutomation: false)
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

        return await Self.open(URL(fileURLWithPath: filePath, isDirectory: false), inRunning: bundleID, at: appURL)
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
        case appOnly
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

        // The pane is chosen; it only counts once the terminal showing it is in front.
        if let tty = chosen?.tty, LandingPlanner.isValidTTY(tty) {
            if resolvedOuter.contains("com.mitchellh.ghostty"), await focusGhostty(tty: tty) { return .exact }
            if resolvedOuter.contains("com.googlecode.iterm2") || resolvedOuter.contains("com.apple.Terminal"),
               await focusTerminalOrITerm(tty: tty, preferred: resolvedOuter.contains("com.googlecode.iterm2") ? .iterm2 : .terminal)
            {
                return .exact
            }
        }
        return await activateRunningApp(bundles: resolvedOuter) ? .appOnly : .failed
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
        return await activateRunningApp(bundles: outerBundles)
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
        return await activateRunningApp(bundles: HostAppKind.wezterm.bundleIDs)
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
        return await activateRunningApp(bundles: HostAppKind.kitty.bundleIDs)
    }

    private func openWarpURL(_ urlString: String) async -> Bool {
        await openURLInRunningApp(urlString, bundles: HostAppKind.warp.bundleIDs)
    }

    // MARK: - Accessibility Window Raise (Ghostty, Warp, Alacritty, VS Code, Cursor, Zed, JetBrains)

    private enum RaisedWindow { case one, oneOfSeveral, none }

    private func focusWindowByAX(cwd: String, bundles: [String]) async -> RaisedWindow {
        guard AXIsProcessTrusted() else { return .none }
        let folderName = (cwd as NSString).lastPathComponent.lowercased()
        let normalizedCwd = URL(fileURLWithPath: cwd).standardizedFileURL.path.lowercased()
        guard !folderName.isEmpty else { return .none }

        // Off the main thread: an app that hangs answers these questions slowly.
        for bid in bundles {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                let appElem = AXUIElementCreateApplication(app.processIdentifier)
                var windowsRef: CFTypeRef?
                AXUIElementSetMessagingTimeout(appElem, 1)
                guard AXUIElementCopyAttributeValue(appElem, "AXWindows" as CFString, &windowsRef) == .success,
                      let windows = windowsRef as? [AXUIElement]
                else { continue }

                var bestWindow: AXUIElement?
                var bestScore = 0, alike = 0
                for win in windows {
                    var score = 0
                    var docRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, "AXDocument" as CFString, &docRef) == .success,
                       let docStr = docRef as? String
                    {
                        let docPath = (URL(string: docStr)?.path ?? docStr).lowercased()
                        score = Self.score(document: docPath, folder: normalizedCwd)
                    }
                    var titleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, "AXTitle" as CFString, &titleRef) == .success,
                       let title = (titleRef as? String)?.lowercased()
                    {
                        if title.contains(normalizedCwd) {
                            score = max(score, 90)
                        } else if Self.title(title, names: folderName) {
                            score = max(score, 50)
                        }
                    }
                    if score > bestScore {
                        bestScore = score
                        bestWindow = win
                        alike = 1
                    } else if score > 0, score == bestScore {
                        alike += 1
                    }
                }

                if let target = bestWindow {
                    _ = AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
                    let raised = AXUIElementPerformAction(target, "AXRaise" as CFString) == .success
                    let pid = app.processIdentifier
                    let inFront = await MainActor.run {
                        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
                        NSApp.yieldActivation(to: app)
                        return app.activate()
                    }
                    guard inFront else { return .none }
                    return raised && alike == 1 && bestScore > Self.aboveScore ? .one : .oneOfSeveral
                }
            }
        }
        return .none
    }

    /// A window on a folder above the session's may be any project's there.
    private static let aboveScore = 10

    /// How surely a window on `document` is the one of `folder`; both lower case.
    package static func score(document: String, folder: String) -> Int {
        let document = document.count > 1 && document.hasSuffix("/") ? String(document.dropLast()) : document
        if document == folder { return 100 }
        if document.hasPrefix(folder + "/") { return 95 }
        return document != "/" && folder.hasPrefix(document + "/") ? aboveScore : 0
    }

    /// Whether a window title names this folder as a word of its own: "api" is not in "rapid-api-docs".
    package static func title(_ title: String, names folder: String) -> Bool {
        title.split { !($0.isLetter || $0.isNumber || "-_.".contains($0)) }.contains { $0 == folder }
            || (folder.contains(" ") && title.contains(folder))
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
                                try
                                    set miniaturized of w to false
                                end try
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
        if await runAppleScript(script, in: "com.googlecode.iterm2") {
            _ = await activateRunningApp(bundles: ["com.googlecode.iterm2"])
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
                                        try
                                            set miniaturized of w to false
                                        end try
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
                if await runAppleScript(script, in: "com.googlecode.iterm2") {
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
                                    try
                                        set miniaturized of w to false
                                    end try
                                    set index of w to 1
                                    activate
                                    return "ok"
                                end if
                            end repeat
                        end repeat
                    end tell
                    return "miss"
                    """
                if await runAppleScript(script, in: "com.apple.Terminal") {
                    _ = await activateRunningApp(bundles: ["com.apple.Terminal"])
                    return true
                }
            }
        }
        return false
    }

    private func runAppleScript(_ source: String, in bundleID: String) async -> Bool {
        // The first time, macOS asks the person whether Pulse may do this: they need longer than a script does.
        let timeout = Self.willAskPermission(for: bundleID) ? 60 : Self.appleScriptTimeout
        let out = await AsyncProcess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/osascript"),
            arguments: ["-e", source],
            timeoutSeconds: timeout
        )
        return out.status == 0 && out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    private static func willAskPermission(for bundleID: String) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        return withExtendedLifetime(target) {
            guard let address = target.aeDesc else { return false }
            return AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, false)
                == OSStatus(errAEEventWouldRequireUserConsent)
        }
    }

    // MARK: - Running-Only App & Editor Activation (macOS 26 yieldActivation)

    private func openURLInRunningApp(_ urlString: String, bundles: [String]) async -> Bool {
        guard let url = URL(string: urlString),
              let (bundleID, appURL) = await runningAppInfo(bundleIDs: bundles)
        else { return false }
        return await Self.open(url, inRunning: bundleID, at: appURL)
    }

    private func openFolderInRunningEditor(cwd: String, bundles: [String]) async -> Bool {
        guard let (bundleID, appURL) = await runningAppInfo(bundleIDs: bundles) else { return false }
        return await Self.open(URL(fileURLWithPath: cwd, isDirectory: true), inRunning: bundleID, at: appURL)
    }

    /// True once the app has taken it.
    @MainActor
    private static func open(_ url: URL, inRunning bundleID: String, at appURL: URL) async -> Bool {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            NSApp.yieldActivation(to: running)
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        return await withCheckedContinuation { done in
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config) { _, error in
                done.resume(returning: error == nil)
            }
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
