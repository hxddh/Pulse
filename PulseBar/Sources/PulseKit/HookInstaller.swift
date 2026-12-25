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
    private var interactiveApproval: Bool
    private var approvalTimeoutSec: Int

    package init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pulseDirectory: URL = SQLiteStore.defaultDirectory(),
        runnerBinaryURL: URL? = nil,
        interactiveApproval: Bool = true,
        approvalTimeoutSec: Int = 45
    ) {
        self.homeDirectory = homeDirectory
        self.pulseDirectory = pulseDirectory
        self.runnerBinaryURL = runnerBinaryURL ?? Self.defaultRunnerBinaryURL()
        self.interactiveApproval = interactiveApproval
        self.approvalTimeoutSec = max(10, min(120, approvalTimeoutSec))
    }

    package func configureApproval(enabled: Bool, timeoutSec: Int) {
        queue.sync {
            self.interactiveApproval = enabled
            self.approvalTimeoutSec = max(10, min(120, timeoutSec))
        }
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

        // Lightweight POSIX sh wrapper: resolves runner path, execs native pulse-hook, never stalls or fails loudly.
        let pointerQuoted = JSONPatcher.shellQuote(runnerPointerURL.path)
        let script = """
            #!/bin/sh
            # Managed by Pulse. Always exits 0 so agent hooks never fail.
            RUNNER=""
            if [ -f \(pointerQuoted) ]; then
              RUNNER="$(head -n 1 \(pointerQuoted) 2>/dev/null)"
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

    private func inspectUnlocked(_ agent: AgentID, diagnostic: AgentDiagnostic) -> AgentConnection {
        let contract = AgentRegistry.contract(
            for: agent,
            interactiveApproval: interactiveApproval,
            approvalTimeoutSec: approvalTimeoutSec
        )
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
                let expectedEvents = Set(contract.events.map(\.name))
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
                    state = .needsUpdate(reason: "points to another Pulse")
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
                            for sub in nested {
                                if let cmd = sub["command"] as? String,
                                   let path = JSONPatcher.extractPulseLauncherPath(from: cmd)
                                {
                                    installedEvents.insert(eventName)
                                    launchers.insert(path)
                                    let isSyncExpected = syncEvents.contains(eventName)
                                    let hasAsyncFlag = (sub["async"] as? Bool) == true
                                    if asyncEntries && isSyncExpected && hasAsyncFlag {
                                        optionsDrifted = true
                                    }
                                    if agent == .claude && eventName == "PermissionRequest" {
                                        let hasSyncFlag = cmd.contains("--sync-decision")
                                        if interactiveApproval != hasSyncFlag {
                                            optionsDrifted = true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                let expectedEvents = Set(contract.events.map(\.name))
                if installedEvents.isEmpty {
                    state = .notInstalled
                } else if launchers != [expectedLauncher] {
                    state = .needsUpdate(reason: "points to another Pulse")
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
                let expectedEvents = Set(contract.events.map(\.name))
                if installedEvents.isEmpty {
                    state = .notInstalled
                } else if launchers != [expectedLauncher] {
                    state = .needsUpdate(reason: "points to another Pulse")
                } else if installedEvents != expectedEvents {
                    state = .needsUpdate(reason: "\(installedEvents.intersection(expectedEvents).count)/\(expectedEvents.count) events")
                } else {
                    state = .installed
                }
            } catch {
                state = .failed("invalid JSON")
            }
        }

        if state == .installed && caveat == nil && diagnostic.lastHeardMs == nil {
            caveat = "installed — nothing heard yet"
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
        let contract = AgentRegistry.contract(
            for: agent,
            interactiveApproval: interactiveApproval,
            approvalTimeoutSec: approvalTimeoutSec
        )
        let configURL = homeDirectory.appendingPathComponent(contract.configPath)
        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let existed = FileManager.default.fileExists(atPath: configURL.path)
        let original = existed ? try String(contentsOf: configURL, encoding: .utf8) : nil
        let (bom, _) = JSONPatcher.splitBOM(original ?? "")
        let crlf = (original ?? "").contains("\r\n")

        let newContent: String
        switch contract.format {
        case .jsModule(let templateName):
            if let existing = original, !existing.contains("PULSE_HOOK") {
                throw InstallError.foreignModuleFile
            }
            newContent = Self.renderJSModule(templateName: templateName, launcherPath: launcherURL.path)

        case .ownedExecJSON(let timeoutSec):
            var hooks: [String: Any] = [:]
            for ev in contract.events {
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

        case .versionedJSON:
            var root = try original.map(JSONPatcher.parseObject) ?? [:]
            root["version"] = root["version"] ?? 1
            var hooks = (root["hooks"] as? [String: Any]) ?? [:]
            for ev in contract.events {
                var arr = (hooks[ev.name] as? [[String: Any]]) ?? []
                arr.removeAll { item in
                    (item["command"] as? String).map(JSONPatcher.isPulseCommand) ?? false
                }
                let cmd = "\(JSONPatcher.shellQuote(launcherURL.path)) \(agent.rawValue) \(ev.name)"
                arr.append(["command": cmd])
                hooks[ev.name] = arr
            }
            root["hooks"] = hooks
            newContent = try JSONPatcher.serialize(root, bom: bom, crlf: crlf)

        case .nestedJSON(let asyncEntries, let syncEvents, let timeouts):
            var root = try original.map(JSONPatcher.parseObject) ?? [:]
            var hooks = (root["hooks"] as? [String: Any]) ?? [:]
            // Strip any previous Pulse entries cleanly (keeping user hooks in shared groups intact!).
            hooks = stripPulseNestedHooks(hooks)

            let clampedTimeout = max(10, min(120, approvalTimeoutSec))
            for ev in contract.events {
                var arr = (hooks[ev.name] as? [[String: Any]]) ?? []
                var cmd = "\(JSONPatcher.shellQuote(launcherURL.path)) \(agent.rawValue) \(ev.name)"
                if agent == .claude && interactiveApproval && ev.name == "PermissionRequest" {
                    cmd += " --sync-decision --decision-timeout=\(clampedTimeout)"
                }
                var handler: [String: Any] = [
                    "type": "command",
                    "command": cmd,
                ]
                if asyncEntries && !syncEvents.contains(ev.name) {
                    handler["async"] = true
                }
                if let timeout = timeouts[ev.name] {
                    handler["timeout"] = timeout
                }
                var group: [String: Any] = ["hooks": [handler]]
                if let matcher = ev.matcher { group["matcher"] = matcher }
                arr.append(group)
                hooks[ev.name] = arr
            }
            root["hooks"] = hooks
            newContent = try JSONPatcher.serialize(root, bom: bom, crlf: crlf)
        }

        // Preserve original ledger baseline if already installed before!
        var ledger = loadLedgerUnlocked()
        let prior = ledger.entries[agent.rawValue]
        let preservedExisted = prior?.existedBefore ?? existed
        let preservedOriginal = prior?.originalContent ?? original

        try writeAtomic(newContent, to: configURL, mode: 0o644)
        ledger.entries[agent.rawValue] = InstallLedgerEntry(
            existedBefore: preservedExisted,
            originalContent: preservedOriginal,
            writtenContent: newContent
        )
        try saveLedgerUnlocked(ledger)
    }

    private func uninstallUnlocked(_ agent: AgentID) throws {
        let contract = AgentRegistry.contract(
            for: agent,
            interactiveApproval: interactiveApproval,
            approvalTimeoutSec: approvalTimeoutSec
        )
        let configURL = homeDirectory.appendingPathComponent(contract.configPath)
        var ledger = loadLedgerUnlocked()
        let entry = ledger.entries[agent.rawValue]

        guard FileManager.default.fileExists(atPath: configURL.path) else {
            ledger.entries.removeValue(forKey: agent.rawValue)
            try? saveLedgerUnlocked(ledger)
            return
        }

        let current = try String(contentsOf: configURL, encoding: .utf8)

        // Exact byte-for-byte restore if untouched since Pulse wrote it!
        if let entry, current == entry.writtenContent {
            if entry.existedBefore, let orig = entry.originalContent {
                try writeAtomic(orig, to: configURL, mode: 0o644)
            } else {
                try FileManager.default.removeItem(at: configURL)
            }
            ledger.entries.removeValue(forKey: agent.rawValue)
            try saveLedgerUnlocked(ledger)
            return
        }

        // User edited the file since install: remove ONLY Pulse's entries cleanly.
        switch contract.format {
        case .jsModule:
            if current.contains("PULSE_HOOK") {
                try FileManager.default.removeItem(at: configURL)
            }
        case .ownedExecJSON:
            if current.contains(launcherURL.path) || current.contains("pulse-hook") {
                try FileManager.default.removeItem(at: configURL)
            }
        case .versionedJSON:
            let (bom, _) = JSONPatcher.splitBOM(current)
            let crlf = current.contains("\r\n")
            var root = try JSONPatcher.parseObject(current)
            if var hooks = root["hooks"] as? [String: Any] {
                for (eventName, val) in hooks {
                    if var arr = val as? [[String: Any]] {
                        arr.removeAll { ($0["command"] as? String).map(JSONPatcher.isPulseCommand) ?? false }
                        hooks[eventName] = arr.isEmpty ? nil : arr
                    }
                }
                root["hooks"] = hooks.isEmpty ? nil : hooks
                let updated = try JSONPatcher.serialize(root, bom: bom, crlf: crlf)
                try writeAtomic(updated, to: configURL, mode: 0o644)
            }
        case .nestedJSON:
            let (bom, _) = JSONPatcher.splitBOM(current)
            let crlf = current.contains("\r\n")
            var root = try JSONPatcher.parseObject(current)
            if let hooks = root["hooks"] as? [String: Any] {
                let cleaned = stripPulseNestedHooks(hooks)
                root["hooks"] = cleaned.isEmpty ? nil : cleaned
                let updated = try JSONPatcher.serialize(root, bom: bom, crlf: crlf)
                try writeAtomic(updated, to: configURL, mode: 0o644)
            }
        }

        ledger.entries.removeValue(forKey: agent.rawValue)
        try saveLedgerUnlocked(ledger)
    }

    private func stripPulseNestedHooks(_ hooks: [String: Any]) -> [String: Any] {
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
            if (obj["disableAllHooks"] as? Bool) == true || (obj["hooksDisabled"] as? Bool) == true {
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
