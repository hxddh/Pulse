import Darwin
import Foundation

// MARK: - Connection Status

package enum InstallState: Equatable, Sendable {
    case installed
    case needsUpdate(reason: String)
    case notInstalled
    case failed(String)

    package var isNeedsUpdate: Bool {
        if case .needsUpdate = self { return true }
        return false
    }

    static let foreignReason = "points to another Pulse"

    /// This Pulse's own hooks, from an earlier version — not another copy's.
    package var isOutdated: Bool {
        if case .needsUpdate(let reason) = self { return reason != Self.foreignReason }
        return false
    }
}

package struct AgentConnection: Equatable, Sendable, Identifiable {
    package var id: AgentID { agent }
    package var agent: AgentID
    package var presentOnMac: Bool
    package var state: InstallState
    package var caveat: String?
    package var diagnostic: AgentDiagnostic

    package init(
        agent: AgentID,
        presentOnMac: Bool,
        state: InstallState,
        caveat: String? = nil,
        diagnostic: AgentDiagnostic = AgentDiagnostic()
    ) {
        self.agent = agent
        self.presentOnMac = presentOnMac
        self.state = state
        self.caveat = caveat
        self.diagnostic = diagnostic
    }
}

// MARK: - Reversible Install Ledger & Hook Installer

package struct InstallLedgerEntry: Codable, Equatable, Sendable {
    package var existedBefore: Bool
    package var originalContent: String?
    package var writtenContent: String
    package var installedAtMs: Int64?
}

package struct InstallLedger: Codable, Equatable, Sendable {
    package var entries: [String: InstallLedgerEntry] = [:]
}

/// Thread-safe, byte-for-byte reversible hook installer serialized on one dedicated queue.
package final class HookInstaller: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.hxddh.pulse.installer")
    package let homeDirectory: URL
    package let pulseDirectory: URL
    package let runnerBinaryURL: URL

    package init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pulseDirectory: URL = SQLiteStore.defaultDirectory(),
        runnerBinaryURL: URL? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.pulseDirectory = pulseDirectory
        self.runnerBinaryURL = runnerBinaryURL ?? Self.defaultRunnerBinaryURL()
    }

    package var launcherURL: URL {
        pulseDirectory.appendingPathComponent("pulse-hook", isDirectory: false)
    }

    package var runnerPointerURL: URL {
        pulseDirectory.appendingPathComponent("hook-runner.path", isDirectory: false)
    }

    private var ledgerURL: URL {
        pulseDirectory.appendingPathComponent("hook-installs.json", isDirectory: false)
    }

    package static func defaultRunnerBinaryURL() -> URL {
        if let bundle = Bundle.main.executableURL {
            let sibling = bundle.deletingLastPathComponent().appendingPathComponent("pulse-hook")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        return URL(fileURLWithPath: "/Applications/Pulse.app/Contents/MacOS/pulse-hook")
    }

    /// Writes/refreshes the stable launcher script and pointer file on launch (serialized on `queue`).
    package func seedLauncher() {
        queue.sync {
            try? ensureLauncherUnlocked()
        }
    }

    /// Puts right what earlier versions left in the agents' settings. Nothing is connected or disconnected.
    /// 47 stopped supporting Antigravity but left its hooks running; 47 to 51 wrote settings files anew, without
    /// their comments and in another order.
    package func tidyEarlierVersions() {
        queue.sync {
            try? removeAntigravityUnlocked()
            for agent in AgentID.allCases { try? restoreLayoutUnlocked(agent) }
        }
    }

    private func removeAntigravityUnlocked() throws {
        let url = Self.target(of: homeDirectory.appendingPathComponent(".gemini/config/hooks.json"))
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("pulse-hook"),
              let own = try JSONPatcher.parseObject(text)["pulse"] as? [String: Any], Self.isOnlyPulse(own)
        else { return }
        let left = try JSONSplice.removing("pulse", from: text)
        if try JSONPatcher.parseObject(left).isEmpty, !left.contains("/") {
            try FileManager.default.removeItem(at: url)
        } else {
            try writeAtomic(left, to: url, mode: Self.mode(of: url))
        }
    }

    /// Whether every command in here is Pulse's.
    private static func isOnlyPulse(_ value: Any) -> Bool {
        func commands(_ value: Any) -> [String] {
            if let list = value as? [Any] { return list.flatMap(commands) }
            guard let object = value as? [String: Any] else { return [] }
            return object.flatMap { key, value in key == "command" ? [value as? String ?? ""] : commands(value) }
        }
        let all = commands(value)
        return !all.isEmpty && all.allSatisfy(JSONPatcher.isPulseCommand)
    }

    private func restoreLayoutUnlocked(_ agent: AgentID) throws {
        let contract = AgentRegistry.contract(for: agent)
        switch contract.format {
        case .jsModule, .ownedExecJSON: return
        case .versionedJSON, .nestedJSON: break
        }
        var ledger = loadLedgerUnlocked()
        let url = Self.target(of: homeDirectory.appendingPathComponent(contract.configPath))
        guard var entry = ledger.entries[agent.rawValue], let original = entry.originalContent,
              let current = try? String(contentsOf: url, encoding: .utf8), current == entry.writtenContent
        else { return }
        let better = try withPulse(original, agent: agent, contract: contract, events: effectiveEvents(for: agent, contract: contract))
        guard better != current, NSDictionary(dictionary: try JSONPatcher.parseObject(better))
            .isEqual(NSDictionary(dictionary: try JSONPatcher.parseObject(current)))
        else { return }
        try writeAtomic(better, to: url, mode: Self.mode(of: url))
        entry.writtenContent = better
        ledger.entries[agent.rawValue] = entry
        try saveLedgerUnlocked(ledger)
    }

    package func inspectAll(diagnostics: StoreDiagnostics) -> [AgentConnection] {
        queue.sync {
            AgentID.allCases.map { inspectUnlocked($0, diagnostic: diagnostics.agents[$0] ?? AgentDiagnostic()) }
        }
    }

    package func install(_ agent: AgentID) -> Result<Void, Error> {
        queue.sync {
            do {
                try ensureLauncherUnlocked()
                try installUnlocked(agent)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    package func uninstall(_ agent: AgentID) -> Result<Void, Error> {
        queue.sync {
            do {
                try uninstallUnlocked(agent)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    package func installAllPresent() -> [AgentID: Error] {
        queue.sync {
            var errors: [AgentID: Error] = [:]
            do {
                try ensureLauncherUnlocked()
            } catch {
                for agent in AgentID.allCases where isVendorPresentUnlocked(agent) {
                    errors[agent] = error
                }
                return errors
            }
            for agent in AgentID.allCases where isVendorPresentUnlocked(agent) {
                do {
                    try installUnlocked(agent)
                } catch {
                    errors[agent] = error
                }
            }
            return errors
        }
    }

    package func uninstallAll() -> [AgentID: Error] {
        queue.sync {
            var errors: [AgentID: Error] = [:]
            for agent in AgentID.allCases {
                do {
                    try uninstallUnlocked(agent)
                } catch {
                    errors[agent] = error
                }
            }
            return errors
        }
    }

    package enum CLISymlinkState: Equatable, Sendable {
        case installed
        case notInstalled
        case conflict(String)
    }

    package var cliSymlinkURL: URL {
        homeDirectory.appendingPathComponent(".local/bin/pulse", isDirectory: false)
    }

    package func inspectCLISymlink() -> CLISymlinkState {
        queue.sync {
            let linkPath = cliSymlinkURL.path
            var st = stat()
            guard Darwin.lstat(linkPath, &st) == 0 else { return .notInstalled }
            if (st.st_mode & S_IFMT) == S_IFLNK,
               let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath)
            {
                if dest == launcherURL.path {
                    return .installed
                }
                return .conflict("points to \(dest)")
            }
            return .conflict("non-symlink file exists at \(linkPath)")
        }
    }

    package func installCLISymlink() -> Result<Void, Error> {
        queue.sync {
            do {
                try ensureLauncherUnlocked()
                let binDir = cliSymlinkURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
                let linkPath = cliSymlinkURL.path
                var st = stat()
                if Darwin.lstat(linkPath, &st) == 0 {
                    if (st.st_mode & S_IFMT) == S_IFLNK {
                        try FileManager.default.removeItem(atPath: linkPath)
                    } else {
                        throw NSError(
                            domain: "PulseCLI",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "Existing non-symlink file at \(linkPath)"]
                        )
                    }
                }
                try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: launcherURL.path)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    package func removeCLISymlink() -> Result<Void, Error> {
        queue.sync {
            do {
                let linkPath = cliSymlinkURL.path
                var st = stat()
                if Darwin.lstat(linkPath, &st) == 0,
                   (st.st_mode & S_IFMT) == S_IFLNK,
                   let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath),
                   dest == launcherURL.path
                {
                    try FileManager.default.removeItem(atPath: linkPath)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    /// Renders a JS module with the concrete launcher path baked in.
    package static func renderJSModule(templateName: String, launcherPath: String) -> String {
        let raw = HookModules.template(named: templateName)
        let jsonPath = (try? JSONSerialization.data(withJSONObject: [launcherPath], options: [.withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { String($0.dropFirst().dropLast()) } ?? "\"\(launcherPath)\""
        return raw.replacingOccurrences(of: "__PULSE_HOOK_PATH__", with: jsonPath)
    }

    // MARK: - Private Serialized Implementation

    private func isVendorPresentUnlocked(_ agent: AgentID) -> Bool {
        let dir = homeDirectory.appendingPathComponent(AgentRegistry.contract(for: agent).vendorDir)
        return FileManager.default.fileExists(atPath: dir.path)
    }

    private func ensureLauncherUnlocked() throws {
        try SQLiteStore.ensurePrivateDirectory(pulseDirectory)
        // Store the current app's native pulse-hook binary path.
        try writeAtomic(runnerBinaryURL.path + "\n", to: runnerPointerURL, mode: 0o600)

        // Lightweight POSIX sh wrapper: resolves runner path without forking `head`, execs native pulse-hook, never fails loudly.
        let pointerQuoted = JSONPatcher.shellQuote(runnerPointerURL.path)
        let script = """
            #!/bin/sh
            # Managed by Pulse. Always exits 0 so agent hooks never fail.
            RUNNER=""
            if [ -f \(pointerQuoted) ]; then
              IFS= read -r RUNNER < \(pointerQuoted) 2>/dev/null || true
            fi
            if [ ! -x "$RUNNER" ]; then
              for cand in "/Applications/Pulse.app/Contents/MacOS/pulse-hook" "$HOME/Applications/Pulse.app/Contents/MacOS/pulse-hook"; do
                if [ -x "$cand" ]; then RUNNER="$cand"; break; fi
              done
            fi
            if [ -x "$RUNNER" ]; then
              exec "$RUNNER" "$@"
            fi
            exit 0
            """
        try writeAtomic(script + "\n", to: launcherURL, mode: 0o700)
    }

    /// Native Claude installs older than 2.1.335 show a settings validation error if `Interrupt` is present.
    package static func claudeSupportsInterrupt(homeDirectory: URL) -> Bool {
        let versionsDir = homeDirectory.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: versionsDir.path) else {
            return true
        }
        let parsed: [(Int, Int, Int)] = entries.compactMap { name in
            let parts = name.split(separator: ".").prefix(3).compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return (parts[0], parts[1], parts[2])
        }
        guard let latest = parsed.max(by: { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.2 < rhs.2
        }) else {
            return true
        }
        if latest.0 != 2 { return latest.0 > 2 }
        if latest.1 != 1 { return latest.1 > 1 }
        return latest.2 >= 335
    }

    private func effectiveEvents(for agent: AgentID, contract: AgentContract) -> [InstalledEventSpec] {
        if agent == .claude && !Self.claudeSupportsInterrupt(homeDirectory: homeDirectory) {
            return contract.events.filter { $0.name != "Interrupt" }
        }
        return contract.events
    }

    private func inspectUnlocked(_ agent: AgentID, diagnostic: AgentDiagnostic) -> AgentConnection {
        let contract = AgentRegistry.contract(for: agent)
        let events = effectiveEvents(for: agent, contract: contract)
        let present = isVendorPresentUnlocked(agent)
        let configURL = homeDirectory.appendingPathComponent(contract.configPath)
        var caveat = checkCaveatUnlocked(agent: agent, contract: contract)

        guard FileManager.default.fileExists(atPath: configURL.path),
              let raw = try? String(contentsOf: configURL, encoding: .utf8)
        else {
            return AgentConnection(
                agent: agent,
                presentOnMac: present,
                state: .notInstalled,
                caveat: caveat,
                diagnostic: diagnostic
            )
        }

        let expectedLauncher = launcherURL.path
        let state: InstallState

        switch contract.format {
        case .jsModule(let templateName):
            let expected = Self.renderJSModule(templateName: templateName, launcherPath: expectedLauncher)
            if raw == expected {
                state = .installed
            } else if raw.contains("PULSE_HOOK") {
                state = .needsUpdate(reason: "new plugin version available")
            } else {
                state = .failed("existing plugin file was not created by Pulse")
            }

        case .ownedExecJSON:
            do {
                let obj = try JSONPatcher.parseObject(raw)
                let hooks = (obj["hooks"] as? [String: Any]) ?? [:]
                let expectedEvents = Set(events.map(\.name))
                let foundEvents = Set(hooks.keys)
                var launchers: Set<String> = []
                for (_, val) in hooks {
                    if let arr = val as? [[String: Any]] {
                        for entry in arr {
                            if let exec = entry["exec"] as? String { launchers.insert(exec) }
                        }
                    }
                }
                if foundEvents == expectedEvents && launchers == [expectedLauncher] {
                    state = .installed
                } else if launchers.isEmpty {
                    state = .notInstalled
                } else if launchers != [expectedLauncher] {
                    state = .needsUpdate(reason: InstallState.foreignReason)
                } else {
                    state = .needsUpdate(reason: "\(foundEvents.intersection(expectedEvents).count)/\(expectedEvents.count) events")
                }
            } catch {
                state = .failed("invalid JSON")
            }

        case .nestedJSON(let asyncEntries, let syncEvents, _):
            do {
                let obj = try JSONPatcher.parseObject(raw)
                guard let hooks = obj["hooks"] as? [String: Any] else {
                    state = .notInstalled
                    break
                }
                var installedEvents: Set<String> = []
                var launchers: Set<String> = []
                var optionsDrifted = false
                let expectedMatchers = Dictionary(uniqueKeysWithValues: events.compactMap { ev in
                    ev.matcher.map { (ev.name, $0) }
                })
                for (eventName, value) in hooks {
                    guard let arr = value as? [[String: Any]] else { continue }
                    for item in arr {
                        if let cmd = item["command"] as? String,
                           let path = JSONPatcher.extractPulseLauncherPath(from: cmd)
                        {
                            installedEvents.insert(eventName)
                            launchers.insert(path)
                        }
                        if let nested = item["hooks"] as? [[String: Any]] {
                            var matchedPulse = false
                            for sub in nested {
                                if let cmd = sub["command"] as? String,
                                   let path = JSONPatcher.extractPulseLauncherPath(from: cmd)
                                {
                                    matchedPulse = true
                                    installedEvents.insert(eventName)
                                    launchers.insert(path)
                                    let isSyncExpected = syncEvents.contains(eventName)
                                    let hasAsyncFlag = (sub["async"] as? Bool) == true
                                    if asyncEntries && isSyncExpected && hasAsyncFlag {
                                        optionsDrifted = true
                                    }
                                    // The approval flags 49.x wrote: ignored by pulse-hook, offered as an update.
                                    if cmd.contains("--sync-decision") {
                                        optionsDrifted = true
                                    }
                                }
                            }
                            if matchedPulse, let expectedMatcher = expectedMatchers[eventName],
                               (item["matcher"] as? String) != expectedMatcher
                            {
                                optionsDrifted = true
                            }
                        }
                    }
                }
                let expectedEvents = Set(events.map(\.name))
                if installedEvents.isEmpty {
                    state = .notInstalled
                } else if launchers != [expectedLauncher] {
                    state = .needsUpdate(reason: InstallState.foreignReason)
                } else if installedEvents != expectedEvents {
                    state = .needsUpdate(reason: "\(installedEvents.intersection(expectedEvents).count)/\(expectedEvents.count) events")
                } else if optionsDrifted {
                    state = .needsUpdate(reason: "hook options changed")
                } else {
                    state = .installed
                }
            } catch {
                state = .failed("invalid JSON")
            }

        case .versionedJSON:
            do {
                let obj = try JSONPatcher.parseObject(raw)
                guard let hooks = obj["hooks"] as? [String: Any] else {
                    state = .notInstalled
                    break
                }
                var installedEvents: Set<String> = []
                var launchers: Set<String> = []
                for (eventName, value) in hooks {
                    guard let arr = value as? [[String: Any]] else { continue }
                    for item in arr {
                        if let cmd = item["command"] as? String,
                           let path = JSONPatcher.extractPulseLauncherPath(from: cmd)
                        {
                            installedEvents.insert(eventName)
                            launchers.insert(path)
                        }
                    }
                }
                let expectedEvents = Set(events.map(\.name))
                if installedEvents.isEmpty {
                    state = .notInstalled
                } else if launchers != [expectedLauncher] {
                    state = .needsUpdate(reason: InstallState.foreignReason)
                } else if installedEvents != expectedEvents {
                    state = .needsUpdate(reason: "\(installedEvents.intersection(expectedEvents).count)/\(expectedEvents.count) events")
                } else {
                    state = .installed
                }
            } catch {
                state = .failed("invalid JSON")
            }
        }

        let ledger = loadLedgerUnlocked()
        let codexRewrittenSinceHeard: Bool = {
            guard agent == .codex, let writtenAt = ledger.entries[agent.rawValue]?.installedAtMs else { return false }
            guard let heardAt = diagnostic.lastHeardMs else { return true }
            return heardAt < writtenAt
        }()
        if state == .installed && caveat == nil && (diagnostic.lastHeardMs == nil || codexRewrittenSinceHeard) {
            // Codex runs no hook before it is trusted there (and re-requires trust whenever hooks.json changes).
            caveat = agent == .codex ? "installed — approve in Codex /hooks if quiet" : "installed — nothing heard yet"
        }

        return AgentConnection(
            agent: agent,
            presentOnMac: present,
            state: state,
            caveat: caveat,
            diagnostic: diagnostic
        )
    }

    private func installUnlocked(_ agent: AgentID) throws {
        let contract = AgentRegistry.contract(for: agent)
        let events = effectiveEvents(for: agent, contract: contract)
        let configURL = Self.target(of: homeDirectory.appendingPathComponent(contract.configPath))
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let existed = FileManager.default.fileExists(atPath: configURL.path)
        let original = existed ? try String(contentsOf: configURL, encoding: .utf8) : nil
        let (bom, _) = JSONPatcher.splitBOM(original ?? "")
        let crlf = (original ?? "").contains("\r\n")

        var ledger = loadLedgerUnlocked()
        let baseline = try beforePulse(original, contract: contract, entry: ledger.entries[agent.rawValue])

        let newContent: String
        switch contract.format {
        case .jsModule(let templateName):
            if let existing = original, !existing.contains("PULSE_HOOK") {
                throw InstallError.foreignModuleFile
            }
            newContent = Self.renderJSModule(templateName: templateName, launcherPath: launcherURL.path)

        case .ownedExecJSON(let timeoutSec):
            var hooks: [String: Any] = [:]
            for ev in events {
                var entry: [String: Any] = [
                    "type": "command",
                    "exec": launcherURL.path,
                    "args": [agent.rawValue, ev.name],
                    "timeoutSec": timeoutSec,
                ]
                if let matcher = ev.matcher { entry["matcher"] = matcher }
                hooks[ev.name] = [entry]
            }
            newContent = try JSONPatcher.serialize(["version": 1, "hooks": hooks], bom: bom, crlf: crlf)

        case .versionedJSON, .nestedJSON:
            newContent = try withPulse(baseline ?? "", agent: agent, contract: contract, events: events)
        }

        try writeAtomic(newContent, to: configURL, mode: Self.mode(of: configURL))
        ledger.entries[agent.rawValue] = InstallLedgerEntry(
            existedBefore: baseline != nil,
            originalContent: baseline,
            writtenContent: newContent,
            installedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try saveLedgerUnlocked(ledger)
    }

    private func uninstallUnlocked(_ agent: AgentID) throws {
        let contract = AgentRegistry.contract(for: agent)
        let configURL = Self.target(of: homeDirectory.appendingPathComponent(contract.configPath))
        var ledger = loadLedgerUnlocked()

        if FileManager.default.fileExists(atPath: configURL.path) {
            let current = try String(contentsOf: configURL, encoding: .utf8)
            if let left = try beforePulse(current, contract: contract, entry: ledger.entries[agent.rawValue]) {
                if left != current { try writeAtomic(left, to: configURL, mode: Self.mode(of: configURL)) }
            } else {
                try FileManager.default.removeItem(at: configURL)
            }
        }
        ledger.entries.removeValue(forKey: agent.rawValue)
        try saveLedgerUnlocked(ledger)
    }

    /// What uninstalling gives back: byte for byte the file as it was before Pulse, as long as nobody has edited it
    /// since; else the file as it is now, without Pulse. Nil when that is no file.
    private func beforePulse(_ current: String?, contract: AgentContract, entry: InstallLedgerEntry?) throws -> String? {
        let untouched = entry != nil && entry?.writtenContent == current
        return try (untouched ? entry?.originalContent : current)
            .flatMap { try withoutPulse($0, contract: contract, prior: entry) }
    }

    /// The file with Pulse's entries taken out, untouched when it has none; nil when nothing else is in it.
    private func withoutPulse(_ text: String, contract: AgentContract, prior: InstallLedgerEntry?) throws -> String? {
        switch contract.format {
        case .jsModule:
            return text.contains("PULSE_HOOK") ? nil : text
        case .ownedExecJSON:
            return text.contains("pulse-hook") ? nil : text
        case .versionedJSON, .nestedJSON:
            guard text.contains("pulse-hook") else { return text }
            let left = try JSONSplice.removingPulse(from: text)
            let root = try JSONPatcher.parseObject(left)
            guard Self.same(root, try JSONPatcher.parseObject(text)) else { throw JSONPatcher.PatchError.invalidJSON }
            // A file Pulse made goes with it, unless the person has put something in it.
            if prior?.existedBefore == false, root.keys.allSatisfy({ $0 == "version" }) { return nil }
            return left
        }
    }

    /// The person's file with Pulse's hooks after their own.
    private func withPulse(_ text: String, agent: AgentID, contract: AgentContract, events: [InstalledEventSpec]) throws -> String {
        let before = try JSONPatcher.parseObject(text)
        _ = try Self.hooks(in: before, for: contract)
        var versioned = false
        let entries = events.map { event -> (event: String, entry: JSONSplice.Value) in
            let command = JSONSplice.Value.string("\(JSONPatcher.shellQuote(launcherURL.path)) \(agent.rawValue) \(event.name)")
            guard case .nestedJSON(let asyncEntries, let syncEvents, let timeouts) = contract.format else {
                versioned = true
                return (event.name, .object([("command", command)]))
            }
            var handler: [(String, JSONSplice.Value)] = [("type", .string("command")), ("command", command)]
            if asyncEntries && !syncEvents.contains(event.name) { handler.append(("async", .bool(true))) }
            if let timeout = timeouts[event.name] { handler.append(("timeout", .int(timeout))) }
            var group: [(String, JSONSplice.Value)] = [("hooks", .array([.object(handler)]))]
            if let matcher = event.matcher { group.insert(("matcher", .string(matcher)), at: 0) }
            return (event.name, .object(group))
        }
        let written = try JSONSplice.adding(entries, version: versioned, to: text)
        guard Self.same(try JSONPatcher.parseObject(written), before) else { throw JSONPatcher.PatchError.invalidJSON }
        return written
    }

    /// Whether two settings files say the same but for Pulse's hooks. Checked before anything is written.
    private static func same(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        func own(_ root: [String: Any]) -> NSDictionary {
            var root = root
            let hooks = stripPulseHooks((root["hooks"] as? [String: Any]) ?? [:])
            root["hooks"] = hooks.isEmpty ? nil : hooks
            if (root["version"] as? Int) == 1 { root["version"] = nil }
            return NSDictionary(dictionary: root)
        }
        return own(a).isEqual(own(b))
    }

    /// The person's hooks. Throws rather than write over something there that is not a list of hooks.
    private static func hooks(in root: [String: Any], for contract: AgentContract) throws -> [String: Any] {
        guard let value = root["hooks"] else { return [:] }
        guard let hooks = value as? [String: Any],
              contract.events.allSatisfy({ hooks[$0.name] == nil || hooks[$0.name] is [[String: Any]] })
        else { throw JSONPatcher.PatchError.hooksNotObject }
        return hooks
    }

    /// The file a link leads to, there or not: a settings file kept elsewhere is written there, and the link stays.
    private static func target(of url: URL) -> URL {
        var url = url
        for _ in 0..<16 {
            guard let next = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else { break }
            url = URL(fileURLWithPath: next, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        }
        return url
    }

    /// The file's own mode; private for a new one, as these files can hold keys.
    private static func mode(of url: URL) -> mode_t {
        var info = stat()
        return Darwin.lstat(url.path, &info) == 0 ? info.st_mode & 0o777 : 0o600
    }

    private static func stripPulseHooks(_ hooks: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (eventName, value) in hooks {
            guard let groups = value as? [[String: Any]] else {
                result[eventName] = value
                continue
            }
            var keptGroups: [[String: Any]] = []
            for var group in groups {
                if var inner = group["hooks"] as? [[String: Any]] {
                    inner.removeAll { ($0["command"] as? String).map(JSONPatcher.isPulseCommand) ?? false }
                    if !inner.isEmpty {
                        group["hooks"] = inner
                        keptGroups.append(group)
                    }
                } else if let cmd = group["command"] as? String, JSONPatcher.isPulseCommand(cmd) {
                    continue
                } else {
                    keptGroups.append(group)
                }
            }
            if !keptGroups.isEmpty {
                result[eventName] = keptGroups
            }
        }
        return result
    }

    private func checkCaveatUnlocked(agent: AgentID, contract: AgentContract) -> String? {
        // Check shadow config file (e.g. Droid ~/.factory/hooks.json overriding settings.json).
        if let shadow = contract.shadowConfigPath {
            let shadowURL = homeDirectory.appendingPathComponent(shadow)
            if FileManager.default.fileExists(atPath: shadowURL.path) {
                return "shadowed by ~/\(shadow)"
            }
        }
        // Check Codex config.toml for explicitly disabled hooks feature flag.
        if agent == .codex {
            let codexConfig = homeDirectory.appendingPathComponent(".codex/config.toml")
            if let toml = try? String(contentsOf: codexConfig, encoding: .utf8) {
                let lowered = toml.lowercased()
                if lowered.contains("codex_hooks = false") || lowered.contains("codex_hooks=false") {
                    return "hooks disabled (codex_hooks = false)"
                }
            }
        }
        // Check BOM-safe JSON off-switches (disableAllHooks / hooksDisabled / allowManagedHooksOnly).
        for rawPath in contract.offSwitchPaths {
            let url = rawPath.hasPrefix("~/")
                ? homeDirectory.appendingPathComponent(String(rawPath.dropFirst(2)))
                : URL(fileURLWithPath: rawPath)
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let obj = try? JSONPatcher.parseObject(text)
            else { continue }
            let nestedHooksDisabled = ((obj["hooks"] as? [String: Any])?["hooksDisabled"] as? Bool) == true
            if (obj["disableAllHooks"] as? Bool) == true || (obj["hooksDisabled"] as? Bool) == true || nestedHooksDisabled {
                return "hooks disabled (disableAllHooks)"
            }
            if (obj["allowManagedHooksOnly"] as? Bool) == true || (obj["strictPluginOnlyCustomization"] as? Bool) == true {
                return "blocked by managed policy"
            }
        }
        return nil
    }

    private func loadLedgerUnlocked() -> InstallLedger {
        guard let data = try? Data(contentsOf: ledgerURL),
              let decoded = try? JSONDecoder().decode(InstallLedger.self, from: data)
        else { return InstallLedger() }
        return decoded
    }

    private func saveLedgerUnlocked(_ ledger: InstallLedger) throws {
        try SQLiteStore.ensurePrivateDirectory(pulseDirectory)
        let data = try JSONEncoder().encode(ledger)
        let text = String(data: data, encoding: .utf8) ?? "{}"
        try writeAtomic(text + "\n", to: ledgerURL, mode: 0o600)
    }

    private func writeAtomic(_ text: String, to url: URL, mode: mode_t) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw InstallError.ioFailed(errno) }
        let bytes = Array(text.utf8)
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if n <= 0 {
                Darwin.close(fd)
                _ = Darwin.unlink(tmp.path)
                throw InstallError.ioFailed(errno)
            }
            written += n
        }
        _ = Darwin.fchmod(fd, mode)
        _ = Darwin.fsync(fd)
        Darwin.close(fd)
        guard Darwin.rename(tmp.path, url.path) == 0 else {
            _ = Darwin.unlink(tmp.path)
            throw InstallError.ioFailed(errno)
        }
    }
}

package enum InstallError: Error, Equatable, Sendable {
    case foreignModuleFile
    case ioFailed(Int32)
}
