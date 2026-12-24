import AppKit
import os

/// Runs a `LandingPlan` on an explicit click. The plan decided what
/// to try (pure, `LandingPlan.make`); this only does it, in order, and says
/// how precisely it landed. Nothing here enumerates running apps.
enum TerminalFocus {
    /// Try each step; the first that succeeds sets the outcome.
    @discardableResult
    static func land(_ plan: LandingPlan) -> LandingOutcome {
        for step in plan.steps where run(step) {
            switch step.precision {
            case .exact: return .exact
            case .window: return .window
            case .app: return .appOnly
            }
        }
        return .failed
    }

    static func run(_ step: LandingStep) -> Bool {
        switch step {
        case .tmuxPane(let pane, let socket, let hostBundleIDs):
            return focusTmuxPane(pane, socket: socket, hostBundleIDs: hostBundleIDs)
        case .zellijPane(let session, let pane, let hostBundleIDs, let itermUniqueID):
            return focusZellijPane(session: session, pane: pane, hostBundleIDs: hostBundleIDs, itermUniqueID: itermUniqueID)
        case .weztermPane(let pane, let socket):
            return runInApp(LandingPlan.weztermBundleID) { bundle in
                LandingPlan.weztermCommand(bundlePath: bundle, pane: pane, socket: socket).map { [$0] } ?? []
            }
        case .kittyWindow(let window, let listenOn):
            return runInApp(LandingPlan.kittyBundleID) { bundle in
                LandingPlan.kittyCommands(bundlePath: bundle, window: window, listenOn: listenOn)
            }
        case .iTermSession(let uniqueID):
            return isRunning(LandingPlan.iTermBundleID)
                && osascriptBool(iTermSessionScript(uniqueID: uniqueID), timeout: focusScriptTimeout)
        case .ttyTab(let tty):
            return focusTTY(tty)
        case .ghosttyTTY(let tty):
            let name = LandingHandle.normalizeTTY(tty)
            return !name.isEmpty && isRunning(LandingPlan.ghosttyBundleID)
                && osascriptBool(ghosttyTerminalScript(tty: name), timeout: focusScriptTimeout)
        case .warpSession(let url):
            return openWarpSession(url)
        case .openConversation(let url, let bundleIDs):
            return openConversation(url, bundleIDs: bundleIDs)
        case .openFolder(let bundleIDs, let path):
            return openFolder(path, bundleIDs: bundleIDs)
        case .activateApp(let bundleIDs):
            return activateRunning(bundleIDs)
        case .activateOwner(let pid):
            return activateOwner(of: pid)
        }
    }

    // MARK: - tmux

    static var tmuxPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let user = NSUserName()
        return [
            "/opt/homebrew/bin/tmux",
            "/usr/local/bin/tmux",
            "/usr/bin/tmux",
            home + "/.nix-profile/bin/tmux",
            "/etc/profiles/per-user/\(user)/bin/tmux",
            "/run/current-system/sw/bin/tmux",
        ]
    }

    /// Select the pane, then bring forward the terminal tab/window hosting a
    /// client that shows its session. When the tmux client lives inside a
    /// background tab of Terminal.app or iTerm2, selecting its client TTY tab
    /// first lands on the exact tab and exact pane.
    private static func focusTmuxPane(_ pane: String, socket: String, hostBundleIDs: [String]) -> Bool {
        guard let tmux = tmuxPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
              let selected = ProcessIO.run(
                  executable: tmux,
                  arguments: LandingPlan.tmuxArguments(pane: pane, socket: socket),
                  timeout: 2,
                  outputLimit: 16 * 1024
              ),
              !selected.timedOut, selected.status == 0
        else { return false }
        let session = String(decoding: selected.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var listArgs: [String] = socket.isEmpty ? [] : ["-S", socket]
        listArgs += ["list-clients", "-F", "#{session_id}\t#{client_pid}\t#{client_tty}"]
        if !session.isEmpty,
           let clients = ProcessIO.run(executable: tmux, arguments: listArgs, timeout: 2, outputLimit: 16 * 1024),
           !clients.timedOut, clients.status == 0 {
            let lines = String(decoding: clients.stdout, as: UTF8.self).split(separator: "\n")
            for line in lines {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count >= 2, fields[0] == session, let pid = Int32(fields[1]) else { continue }
                if fields.count >= 3 {
                    let clientTTY = String(fields[2])
                    if !clientTTY.isEmpty, focusTTY(clientTTY) { return true }
                }
                if activateOwner(of: pid) { return true }
            }
        }
        return activateRunning(hostBundleIDs)
    }

    // MARK: - Zellij

    /// Where Homebrew, a manual install, cargo, and Nix put it: a GUI app has
    /// no `PATH` to search.
    static var zellijPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let user = NSUserName()
        return [
            "/opt/homebrew/bin/zellij",
            "/usr/local/bin/zellij",
            home + "/.cargo/bin/zellij",
            home + "/.nix-profile/bin/zellij",
            "/etc/profiles/per-user/\(user)/bin/zellij",
            "/run/current-system/sw/bin/zellij",
        ]
    }

    /// Focus the pane in its session, then bring its outer terminal tab or app forward.
    private static func focusZellijPane(session: String, pane: String, hostBundleIDs: [String], itermUniqueID: String) -> Bool {
        guard let zellij = zellijPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
              let result = ProcessIO.run(
                  executable: zellij,
                  arguments: LandingPlan.zellijArguments(session: session, pane: pane),
                  timeout: hostCommandTimeout,
                  outputLimit: 16 * 1024
              ),
              !result.timedOut, result.status == 0
        else { return false }
        if !itermUniqueID.isEmpty,
           isRunning(LandingPlan.iTermBundleID),
           osascriptBool(iTermSessionScript(uniqueID: itermUniqueID), timeout: focusScriptTimeout) {
            return true
        }
        return activateRunning(hostBundleIDs)
    }

    // MARK: - A terminal's own CLI (WezTerm, kitty)

    /// A terminal's CLI may take this long to answer; past it the click
    /// falls through to the app instead of freezing the menu bar.
    static let hostCommandTimeout: TimeInterval = 2

    /// Run the first of `commands` whose program exists inside the running
    /// app's bundle — the app found by bundle id, its CLI by the bundle's
    /// own path, never a shell or `PATH` (a GUI app has none) and never a
    /// path read from the log — then bring that app forward. Executing it
    /// is the click's action: nothing runs to observe a session. A terminal
    /// that is not running holds no session, so nothing is launched.
    private static func runInApp(_ bundleID: String, commands: (String) -> [LandingPlan.HostCommand]) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
              let bundle = app.bundleURL?.path,
              let command = commands(bundle).first(where: { FileManager.default.isExecutableFile(atPath: $0.executable) }),
              let result = ProcessIO.run(
                  executable: command.executable,
                  arguments: command.arguments,
                  environment: command.environment(over: ProcessInfo.processInfo.environment),
                  timeout: hostCommandTimeout,
                  outputLimit: 16 * 1024
              ),
              !result.timedOut, result.status == 0
        else { return false }
        return app.activate()
    }

    // MARK: - Apps

    /// A running app, by bundle id. A terminal that is not running cannot
    /// hold the session, so nothing is launched.
    private static func activateRunning(_ bundleIDs: [String]) -> Bool {
        for bid in bundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first,
               app.activate() {
                return true
            }
        }
        return false
    }

    /// The first regular app on the process's parent chain.
    private static func activateOwner(of pid: Int32) -> Bool {
        var current = pid
        var seen: Set<Int32> = []
        for _ in 0..<HookLanding.maxDepth {
            guard current > 1, !seen.contains(current) else { return false }
            seen.insert(current)
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular {
                return app.activate()
            }
            guard let parent = PromptVisibility.parentPID(of: current) else { return false }
            current = parent
        }
        return false
    }

    /// `open -b <bundle> <folder>` — no Automation TCC; lands on the folder in
    /// that editor. The call still needs a deadline: a host app slow to launch, or stuck behind its own
    /// dialog, would otherwise freeze the menu bar.
    private static func openFolder(_ path: String, bundleIDs: [String]) -> Bool {
        let resolved = GitBranch.worktreeRoot(cwd: path)
        var isDir: ObjCBool = false
        let target = (FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir) && isDir.boolValue) ? resolved : path
        isDir = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue else { return false }
        for bid in bundleIDs {
            guard let result = ProcessIO.run(
                executable: "/usr/bin/open",
                arguments: ["-b", bid, target],
                timeout: 5
            ) else { continue }
            if !result.timedOut, result.status == 0 { return true }
        }
        return false
    }

    /// Terminal / iTerm tab select — only on a click; macOS asks its own
    /// Automation question the first time, and a denial reads as no match.
    ///
    /// Only a terminal that is already running is asked: `tell application`
    /// launches an app that is not, so a click meant for iTerm used to open
    /// Terminal.app (and the other way round) just to search it for a tab it
    /// could not have. Each script activates its app only on a match.
    static func focusTTY(_ raw: String) -> Bool {
        let tty = LandingHandle.normalizeTTY(raw)
        guard !tty.isEmpty else { return false }
        if isRunning(LandingPlan.terminalBundleID), focusTerminalAppTTY(tty) { return true }
        if isRunning(LandingPlan.iTermBundleID), focusITermTTY(tty) { return true }
        return false
    }

    /// A tab search that has not answered in this long will not. Landing
    /// runs off the main thread, so this can leave room for the person to
    /// read and answer macOS's Automation question on the first click
    /// (the script waits on it) without freezing anything.
    static let focusScriptTimeout: TimeInterval = 45

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private static func focusTerminalAppTTY(_ tty: String) -> Bool {
        osascriptBool(terminalTabScript(tty: tty), timeout: focusScriptTimeout)
    }

    private static func focusITermTTY(_ tty: String) -> Bool {
        osascriptBool(iTermTabScript(tty: tty), timeout: focusScriptTimeout)
    }

    /// The Terminal.app tab search. Internal so a test can hold the rule
    /// that `activate` runs only on a match.
    static func terminalTabScript(tty: String) -> String {
        let escaped = tty.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "Terminal"
          repeat with w in windows
            repeat with t in tabs of w
              try
                set ttyName to (tty of t as text)
                if ttyName is "/dev/\(escaped)" or ttyName is "\(escaped)" then
                  set selected of t to true
                  set frontmost of w to true
                  activate
                  return true
                end if
              end try
            end repeat
          end repeat
        end tell
        return false
        """
    }

    /// Ghostty's terminal search (its AppleScript dictionary, 1.4+: each
    /// `terminal` has a `tty`; `focus` selects the split and brings its
    /// window forward). Same rule: `activate` only on a match. An older
    /// Ghostty has no `tty` property — the `try` swallows it and nothing
    /// matches.
    static func ghosttyTerminalScript(tty: String) -> String {
        let escaped = tty.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application id "\(LandingPlan.ghosttyBundleID)"
          repeat with t in terminals
            try
              set ttyName to (tty of t as text)
              if ttyName is "/dev/\(escaped)" or ttyName is "\(escaped)" then
                focus t
                activate
                return true
              end if
            end try
          end repeat
        end tell
        return false
        """
    }

    /// Warp's own link to the pane, opened by Launch Services — only a link
    /// in Warp's exact shape (`LandingPlan.isWarpFocusURL`), only while Warp
    /// runs (opening it must not launch Warp onto nothing).
    private static func openWarpSession(_ raw: String) -> Bool {
        guard LandingPlan.isWarpFocusURL(raw), let url = URL(string: raw) else { return false }
        let bundles = LandingPlan.termPrograms["warpterminal"] ?? []
        guard bundles.contains(where: isRunning) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// An agent's own link to one conversation, handed to its own app — by
    /// bundle id, never whatever claims the scheme — and only while that app
    /// runs: a closed one is not launched by a click on a lamp.
    private static func openConversation(_ raw: String, bundleIDs: [String]) -> Bool {
        guard let url = URL(string: raw) else { return false }
        let app = bundleIDs.lazy
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .first { !$0.isTerminated }
        guard let location = app?.bundleURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let opened = DispatchSemaphore(value: 0)
        let failed = OSAllocatedUnfairLock(initialState: true)
        NSWorkspace.shared.open([url], withApplicationAt: location, configuration: configuration) { _, error in
            failed.withLock { $0 = error != nil }
            opened.signal()
        }
        // Off the main thread (`StatusStore.land`); no answer is no landing,
        // and the next step brings the app forward.
        guard opened.wait(timeout: .now() + 5) == .success else { return false }
        return !failed.withLock { $0 }
    }

    /// The iTerm tab search; same rule.
    static func iTermTabScript(tty: String) -> String {
        let escaped = tty.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "iTerm"
          repeat with w in windows
            repeat with t in tabs of w
              repeat with s in sessions of t
                try
                  set ttyName to (tty of s as text)
                  if ttyName is "/dev/\(escaped)" or ttyName is "\(escaped)" then
                    select w
                    select t
                    activate
                    return true
                  end if
                end try
              end repeat
            end repeat
          end repeat
        end tell
        return false
        """
    }

    /// iTerm2's session by `unique id` (the part of `ITERM_SESSION_ID` after
    /// the colon) — only on a click, only when
    /// iTerm is running; activates only on a match.
    static func iTermSessionScript(uniqueID: String) -> String {
        let escaped = uniqueID.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "iTerm"
          repeat with w in windows
            repeat with t in tabs of w
              repeat with s in sessions of t
                try
                  if (unique id of s as text) is "\(escaped)" then
                    select w
                    select t
                    select s
                    activate
                    return true
                  end if
                end try
              end repeat
            end repeat
          end repeat
        end tell
        return false
        """
    }

    /// Internal for the same reason as `focusTTY`.
    ///
    /// Bounded: `ProcessIO.run` drains both pipes and kills the child at the
    /// deadline, so a scripted app that never answers cannot hang the caller.
    /// The default is generous for callers that type text; the tab search
    /// passes `focusScriptTimeout`.
    static func osascriptBool(_ source: String, timeout: TimeInterval = 30) -> Bool {
        guard let result = ProcessIO.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", source],
            timeout: timeout,
            outputLimit: 64 * 1024
        ), !result.timedOut, result.status == 0 else { return false }
        let text = String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return text.contains("true")
    }
}

/// Reveal the tray directly.
///
/// This intentionally has no Accessibility or Apple Events fallback. A
/// reopen and a notification action call the status item owned by this
/// process, so they cannot trigger an Automation permission prompt.
///
/// Prefer `StatusStore.requestTrayReveal(key:)` when a concrete Waiting row
/// should be selected after open (Go-Look Closure).
enum TrayReveal {
    static func show() {
        Task { @MainActor in
            StatusItemController.shared?.show()
        }
    }
}
