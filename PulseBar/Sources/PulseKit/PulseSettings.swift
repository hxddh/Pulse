import Foundation

/// Notification banner sound preference.
package enum NotificationSound: String, CaseIterable, Sendable, Codable {
    case `default`
    case distinct
    case silent
}

/// One agent's banners: the one place every interruption an agent can
/// cause is chosen. The lamp, the tray and the count say everything
/// whatever this is — it decides only what interrupts.
package enum BannerPolicy: String, CaseIterable, Sendable, Codable {
    /// No banner at all.
    case off
    /// A banner when it needs you (the default).
    case waits
    /// That, and one when a turn of `PulseSettings.longTurnSeconds` or more
    /// finishes.
    case waitsAndLongTurns
    /// That, and one when any turn finishes.
    case waitsAndTurns
}

/// How much text sits beside the menu-bar lamp.
package enum MenuBarStyle: String, CaseIterable, Sendable, Codable {
    /// Default: icon alone unless blocked (then `2 · 4m`).
    case minimal
    /// Icon alone always — ideal for crowded MacBook notches.
    case compact
    /// Shows compact active/done counts even when nothing is blocked.
    case counts
}

/// User settings as a value, saved as `settings.json` (0600, `PrivateFile`).
///
/// Whether Pulse opens at login, whether the person removed the hooks on
/// purpose, whether the global shortcuts are on, and notification preferences.
/// Decoding is tolerant — a missing or mistyped key is its default, an unknown
/// key is ignored — so one bad field never costs the rest of the file.
package struct PulseSettings: Equatable, Codable, Sendable {
    package var launchAtLogin = false
    /// Set when the user removes the hooks: the tray stops suggesting
    /// them. Installing again clears it.
    package var hooksNudgeOff = false
    /// The global shortcut (⌃⌥⌘P) opens the tray on the oldest wait.
    package var globalShortcut = true
    /// Optional second global shortcut (⌃⌥⌘↩) jumps straight to the oldest
    /// blocked terminal without opening the tray.
    package var directJumpShortcut = false
    /// Each agent's banners; an agent not listed has the default (`waits`).
    /// Replaces 40.2's three settings — `mutedAgents`, `notifyDoneAgents`,
    /// `notifyLongTurnSeconds` — which are still read once, never written.
    package var banners: [AgentID: BannerPolicy] = [:]
    /// Whether Pulse banners play the system notification sound.
    package var notificationSound: NotificationSound = .default
    /// Epoch ms until which all notification banners are snoozed (0 = off).
    /// The menu-bar lamp still lights red honestly.
    package var quietUntilMs: Int64 = 0
    /// The chord the global shortcut uses.
    package var shortcut: ShortcutChoice = .default
    /// The tray groups its rows by project.
    package var groupByProject = false
    /// Menu bar label density beside the lamp.
    package var menuBarStyle: MenuBarStyle = .minimal
    /// Show a minimal non-activating floating beacon pill while any agent is waiting
    /// (visible even over Full Screen spaces; hidden when nothing is blocked).
    package var floatingBeacon = false
    /// Where the person left the beacon: its origin in screen points and
    /// which edge it hugs. nil until it is first dragged (the default corner).
    package var beaconPlace: BeaconPlace?

    package struct BeaconPlace: Equatable, Sendable, Codable {
        package var x: Double
        package var y: Double
        package var anchorRight: Bool

        package init(x: Double, y: Double, anchorRight: Bool) {
            self.x = x
            self.y = y
            self.anchorRight = anchorRight
        }
    }

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case launchAtLogin, hooksNudgeOff, globalShortcut, directJumpShortcut
        case banners, notificationSound
        // 40.2 and earlier: read to carry the choice over, never written.
        case mutedAgents, notifyDoneAgents, notifyLongTurnSeconds
        case quietUntilMs, shortcut, groupByProject, menuBarStyle, floatingBeacon
        case beaconPlace
    }

    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false
        hooksNudgeOff = (try? c.decodeIfPresent(Bool.self, forKey: .hooksNudgeOff)) ?? false
        globalShortcut = (try? c.decodeIfPresent(Bool.self, forKey: .globalShortcut)) ?? true
        directJumpShortcut = (try? c.decodeIfPresent(Bool.self, forKey: .directJumpShortcut)) ?? false
        if let stored = (try? c.decodeIfPresent([String: String].self, forKey: .banners)) ?? nil {
            var map: [AgentID: BannerPolicy] = [:]
            for (raw, value) in stored {
                if let agent = AgentID(rawValue: raw), let policy = BannerPolicy(rawValue: value) { map[agent] = policy }
            }
            banners = map
        } else {
            let muted = ((try? c.decodeIfPresent([String].self, forKey: .mutedAgents)) ?? nil) ?? []
            let done = ((try? c.decodeIfPresent([String].self, forKey: .notifyDoneAgents)) ?? nil) ?? []
            let long = ((try? c.decodeIfPresent(Int.self, forKey: .notifyLongTurnSeconds)) ?? nil) ?? 0
            banners = Self.carried(muted: Set(muted.compactMap(AgentID.init(rawValue:))),
                                   done: Set(done.compactMap(AgentID.init(rawValue:))),
                                   longTurns: long > 0)
        }
        let soundRaw = (try? c.decodeIfPresent(String.self, forKey: .notificationSound)) ?? nil
        notificationSound = soundRaw.flatMap(NotificationSound.init(rawValue:)) ?? .default
        let quiet = (try? c.decodeIfPresent(Int64.self, forKey: .quietUntilMs)) ?? 0
        quietUntilMs = max(0, quiet)
        let chord = (try? c.decodeIfPresent(String.self, forKey: .shortcut)) ?? nil
        shortcut = chord.flatMap(ShortcutChoice.init(rawValue:)) ?? .default
        groupByProject = (try? c.decodeIfPresent(Bool.self, forKey: .groupByProject)) ?? false
        let barRaw = (try? c.decodeIfPresent(String.self, forKey: .menuBarStyle)) ?? nil
        menuBarStyle = barRaw.flatMap(MenuBarStyle.init(rawValue:)) ?? .minimal
        floatingBeacon = (try? c.decodeIfPresent(Bool.self, forKey: .floatingBeacon)) ?? false
        let place = (try? c.decodeIfPresent(BeaconPlace.self, forKey: .beaconPlace)) ?? nil
        beaconPlace = place.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
    }

    package func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(hooksNudgeOff, forKey: .hooksNudgeOff)
        try c.encode(globalShortcut, forKey: .globalShortcut)
        try c.encode(directJumpShortcut, forKey: .directJumpShortcut)
        var stored: [String: String] = [:]
        for (agent, policy) in banners where policy != .waits { stored[agent.rawValue] = policy.rawValue }
        try c.encode(stored, forKey: .banners)
        try c.encode(notificationSound.rawValue, forKey: .notificationSound)
        try c.encode(quietUntilMs, forKey: .quietUntilMs)
        try c.encode(shortcut.rawValue, forKey: .shortcut)
        try c.encode(groupByProject, forKey: .groupByProject)
        try c.encode(menuBarStyle.rawValue, forKey: .menuBarStyle)
        try c.encode(floatingBeacon, forKey: .floatingBeacon)
        try c.encodeIfPresent(beaconPlace, forKey: .beaconPlace)
    }

    /// Whether banners are temporarily snoozed at `nowMs`.
    package func isQuiet(at nowMs: Int64) -> Bool {
        quietUntilMs > nowMs
    }

    /// Remaining quiet duration label at `nowMs`, or nil when not snoozed.
    package func quietRemaining(at nowMs: Int64, lang: ResolvedLanguage) -> String? {
        guard quietUntilMs > nowMs else { return nil }
        let seconds = max(60, Double(quietUntilMs - nowMs) / 1000.0)
        return L10n.duration(seconds, lang)
    }

    /// A turn this long (seconds) or longer is a long turn.
    package static let longTurnSeconds = 300

    /// `agent`'s banners.
    package func banner(_ agent: AgentID) -> BannerPolicy { banners[agent] ?? .waits }

    /// The settings with `agent`'s banners set (the default is not stored).
    package func setting(_ agent: AgentID, _ policy: BannerPolicy) -> PulseSettings {
        var next = self
        next.banners[agent] = policy == .waits ? nil : policy
        return next
    }

    /// No banner at all for `agent` ("muted"): the lamp still says it.
    package func isMuted(_ agent: AgentID) -> Bool { banner(agent) == .off }

    /// The agents with no banners, in roster order.
    package var mutedAgents: [AgentID] { AgentID.allCases.filter(isMuted) }

    /// Every finished turn of `agent` posts a "Done" banner.
    package func notifiesDone(_ agent: AgentID) -> Bool { banner(agent) == .waitsAndTurns }

    /// A long finished turn of `agent` posts a "Done" banner.
    package func notifiesLongTurns(_ agent: AgentID) -> Bool { banner(agent) == .waitsAndLongTurns }

    /// Any agent's finished turn can post a banner.
    package var notifiesAnyTurn: Bool {
        banners.values.contains { $0 == .waitsAndTurns || $0 == .waitsAndLongTurns }
    }

    /// 40.2's three choices as one policy per agent: muted is `off`; a
    /// "notify when a turn finishes" agent is `waitsAndTurns`; with the
    /// long-turn reminder on (any threshold — it is five minutes now), every
    /// other agent is `waitsAndLongTurns`. Pure.
    package static func carried(muted: Set<AgentID>, done: Set<AgentID>, longTurns: Bool) -> [AgentID: BannerPolicy] {
        var map: [AgentID: BannerPolicy] = [:]
        for agent in AgentID.allCases {
            if muted.contains(agent) { map[agent] = .off }
            else if done.contains(agent) { map[agent] = .waitsAndTurns }
            else if longTurns { map[agent] = .waitsAndLongTurns }
        }
        return map
    }

    /// One-line summary for the debug log.
    package var debugDescription: String {
        "login=\(launchAtLogin) hooksNudgeOff=\(hooksNudgeOff) shortcut=\(globalShortcut ? shortcut.display : "off") directJump=\(directJumpShortcut) group=\(groupByProject) bar=\(menuBarStyle.rawValue) beacon=\(floatingBeacon) sound=\(notificationSound.rawValue) quiet=\(quietUntilMs) banners=\(AgentID.allCases.map { "\($0.rawValue):\(banner($0).rawValue)" })"
    }

    // MARK: - On disk

    package static let readLimit = 64 * 1024

    /// Where `settings.json` lives: next to `events.tsv`, so `PULSE_HOME`
    /// moves both. A `home` (tests) names a home directory instead.
    package static func directory(home: URL? = nil) -> URL {
        guard let home else { return EventLog.directory }
        return home.appendingPathComponent("Library/Application Support/Pulse", isDirectory: true)
    }

    /// Where `settings.json` is.
    package static func fileURL(home: URL? = nil) -> URL {
        directory(home: home).appendingPathComponent("settings.json")
    }

    /// The saved settings, or the defaults when there is no readable file.
    package static func load(home: URL? = nil) -> PulseSettings {
        loadIfPresent(home: home) ?? PulseSettings()
    }

    /// The saved settings, or nil when there is no readable `settings.json`.
    package static func loadIfPresent(home: URL? = nil) -> PulseSettings? {
        guard let data = SafeRead.regularFile(atPath: fileURL(home: home).path, limit: readLimit) else {
            return nil
        }
        return try? JSONDecoder().decode(PulseSettings.self, from: data)
    }

    @discardableResult
    package func save(home: URL? = nil) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(self) else { return false }
        return PrivateFile.write(data, to: Self.fileURL(home: home))
    }
}
