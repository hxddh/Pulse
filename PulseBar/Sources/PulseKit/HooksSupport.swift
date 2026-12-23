import Foundation

package enum HooksSupport {
    /// Where the hook work stands: what no agent's `Connection` can say.
    /// Which agents carry Pulse's hook is each one's install
    /// (`inspect`); an agent the last run could not do carries its failure
    /// there too (`Connection.make`).
    package enum Status: Equatable {
        /// Not read yet.
        case unknown
        /// An install or removal is running; the buttons wait for it.
        case working
        /// Read. `failed`: agents whose last install or removal did not
        /// happen, and why — the others were done all the same.
        case ready(failed: [AgentID: HooksInstaller.Failure] = [:])
        /// Nothing could be done (the launcher itself could not be written).
        case launcherFailed(HooksInstaller.Failure)

        /// The status line, with how many agents carry the hook.
        package func label(installed: Int, lang: ResolvedLanguage) -> String {
            switch self {
            case .unknown: return L10n.t(.hooksUnknown, lang)
            case .working: return L10n.t(.hooksWorking, lang)
            case .ready(let failed):
                var text = installed == 0
                    ? L10n.t(.hooksMissing, lang)
                    : String(format: L10n.t(.hooksInstalledCount, lang), installed, AgentID.allCases.count)
                if !failed.isEmpty { text += " · " + HooksSupport.failureText(failed, lang: lang) }
                return text
            case .launcherFailed(let failure):
                return "\(L10n.t(.hooksFailed, lang)) · \(failure.text(lang))"
            }
        }

        /// The agents the last install or removal could not do.
        package var failures: [AgentID: HooksInstaller.Failure] {
            if case .ready(let failed) = self { return failed }
            return [:]
        }

        package var isWorking: Bool { self == .working }
    }

    /// "Cursor: its hooks file is not valid JSON…", one per agent, in
    /// roster order — words from `L10n`, never an installer's message (it
    /// names paths, and it is English).
    package static func failureText(_ failed: [AgentID: HooksInstaller.Failure], lang: ResolvedLanguage) -> String {
        AgentID.priority.compactMap { agent in
            failed[agent].map { String(format: L10n.t(.hooksAgentFailed, lang), agent.displayName, $0.text(lang)) }
        }.joined(separator: " · ")
    }

    package static func supportDir() -> URL {
        if let home = HooksInstaller.homeOverride {
            return home.appendingPathComponent("Library/Application Support/Pulse")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Pulse")
    }

    /// Ensure the native `pulse-hook` launcher exists, points at this app,
    /// and quietly upgrades any untouched Pulse-owned module files (`pi.js`,
    /// `opencode.js`, `copilot/hooks/pulse.json`) to the version shipped here.
    package static func seedAssets() {
        try? FileManager.default.createDirectory(at: supportDir(), withIntermediateDirectories: true)
        try? HooksInstaller.ensureLauncher()
        HooksInstaller.refreshRunnerPath()
        _ = HooksInstaller.syncOwnedModulesIfUntouched()
    }

    /// How one agent's config carries Pulse's hook, read now: whole, partly
    /// (not every event of its contract, or one it no longer has), through
    /// a launcher that is not this Pulse's or cannot run, an outdated module
    /// version, or not at all.
    /// One small read per agent; Settings opening, an install and the launch call it
    /// — never the scan path.
    package static func inspect(_ agent: AgentID) -> Connection.Install {
        guard let text = try? String(contentsOf: HooksInstaller.configURL(for: agent), encoding: .utf8) else {
            return .notInstalled
        }
        let launcher = HooksInstaller.launcherURL.path
        let moduleMatches: Bool
        if let expected = HooksInstaller.expectedOwnedContent(for: agent) {
            moduleMatches = (text == expected)
        } else {
            moduleMatches = HooksInstaller.backgroundHooksAreAsync(agent, text: text)
        }
        return Connection.Install.classify(
            contract: Set(agent.spec.hooks.events.map(\.name)),
            installed: HooksInstaller.installedEvents(agent, text: text),
            launchers: HooksInstaller.launcherPaths(in: text),
            expected: launcher,
            launcherRuns: FileManager.default.isExecutableFile(atPath: launcher),
            runnerRuns: runnerRuns(),
            moduleMatches: moduleMatches
        )
    }

    /// Every agent's install, read now.
    package static func inspectAll() -> [AgentID: Connection.Install] {
        Dictionary(uniqueKeysWithValues: AgentID.allCases.map { ($0, inspect($0)) })
    }

    /// What else one agent's config says, read now and read only: a vendor
    /// setting that silences every hook (`HookContract.offSwitches` —
    /// Claude's settings and its managed settings, never a transcript), and
    /// when the file Pulse edits last changed. A home-relative path is under
    /// `HooksInstaller.homeURL`, an absolute one is the system's.
    package static func config(_ agent: AgentID) -> Connection.Config {
        let fm = FileManager.default
        func url(_ path: String) -> URL {
            path.hasPrefix("/") ? URL(fileURLWithPath: path) : HooksInstaller.homeURL.appendingPathComponent(path)
        }
        let offBy = Connection.offBy(
            agent.spec.hooks.offSwitches,
            read: { try? String(contentsOf: url($0), encoding: .utf8) },
            list: { (try? fm.contentsOfDirectory(atPath: url($0).path)) ?? [] }
        )
        let modified = (try? fm.attributesOfItem(atPath: HooksInstaller.configURL(for: agent).path))?[.modificationDate] as? Date
        let changedMs = modified.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
        return Connection.Config(offBy: offBy, changedMs: changedMs)
    }

    /// Every agent's `config`, read now.
    package static func configAll() -> [AgentID: Connection.Config] {
        Dictionary(uniqueKeysWithValues: AgentID.allCases.map { ($0, config($0)) })
    }

    /// Whether the app `hook-runner.path` names can run. No file, or an
    /// empty one, is fine: the launcher then looks in the Applications
    /// folders itself.
    package static func runnerRuns() -> Bool {
        guard let text = try? String(contentsOf: HooksInstaller.runnerPathURL, encoding: .utf8) else { return true }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty || FileManager.default.isExecutableFile(atPath: path)
    }

    /// Installs and removals run one at a time, on this queue: two clicks
    /// never edit the same config at once.
    package static let installQueue = DispatchQueue(label: "io.github.hxddh.pulse.hooks-install", qos: .userInitiated)

    /// Settings' and the setup card's one job: install every agent on this
    /// Mac, or remove every agent's hook.
    package enum Job: Equatable, Sendable {
        case install
        case uninstall
    }

    /// Do one job. `previous`: the failures already said, kept for the
    /// agents this job did not touch — an install that skips an agent not on
    /// this Mac does not forget why its last install failed.
    @discardableResult
    package static func run(_ job: Job, previous: [AgentID: HooksInstaller.Failure] = [:]) -> Status {
        switch job {
        case .install: return install(previous: previous)
        case .uninstall: return uninstall(previous: previous)
        }
    }

    /// Remove Pulse hooks from every agent's config (or `agents`). One
    /// agent's failure does not stop the others; the status names it.
    @discardableResult
    package static func uninstall(agents: [AgentID]? = nil, previous: [AgentID: HooksInstaller.Failure] = [:]) -> Status {
        installQueue.sync {
            seedAssets()
            let results = HooksInstaller.uninstall(agents: agents ?? AgentID.priority)
            return status(after: results, keeping: previous)
        }
    }

    /// Install the native `pulse-hook` into every present agent's config
    /// (or exactly `agents`).
    @discardableResult
    package static func install(agents: [AgentID]? = nil, previous: [AgentID: HooksInstaller.Failure] = [:]) -> Status {
        installQueue.sync {
            seedAssets()
            do {
                return status(after: try HooksInstaller.install(agents: agents), keeping: previous)
            } catch {
                let failure = HooksInstaller.failure(of: error)
                DebugLog.write("hooks install failed \(failure.rawValue): \(DebugLog.error(error))")
                return .launcherFailed(failure)
            }
        }
    }

    /// Which agents could not be done: this run's failures, plus
    /// `keeping`'s for the agents this run did not touch.
    package static func status(
        after results: [HooksInstaller.AgentResult],
        keeping previous: [AgentID: HooksInstaller.Failure] = [:]
    ) -> Status {
        .ready(failed: failures(after: results, keeping: previous))
    }

    /// This run's failures, plus the earlier ones of agents it did not
    /// touch. Pure.
    package static func failures(
        after results: [HooksInstaller.AgentResult],
        keeping previous: [AgentID: HooksInstaller.Failure]
    ) -> [AgentID: HooksInstaller.Failure] {
        let touched = Set(results.map(\.agent))
        var failed = previous.filter { !touched.contains($0.key) }
        for result in results {
            if let failure = result.failure { failed[result.agent] = failure }
        }
        return failed
    }
}

extension HooksInstaller.Failure {
    /// Why, in the person's language — the one wording Settings' state, its
    /// status line and the tray's notice all use.
    package func text(_ lang: ResolvedLanguage) -> String {
        switch self {
        case .invalidJSON: return L10n.t(.hooksFailureInvalidJSON, lang)
        case .notOurs: return L10n.t(.hooksFailureNotOurs, lang)
        case .unwritable: return L10n.t(.hooksFailureUnwritable, lang)
        case .hasComments: return L10n.t(.hooksFailureHasComments, lang)
        case .unexpectedShape: return L10n.t(.hooksFailureShape, lang)
        }
    }
}
