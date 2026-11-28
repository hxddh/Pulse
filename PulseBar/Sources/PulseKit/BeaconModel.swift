import Foundation

/// Pure value model for the optional Floating Waiting Beacon HUD.
///
/// The beacon is completely invisible (`make` returns `nil`) whenever no agent
/// is blocked. The moment any agent needs user attention — even in Full Screen
/// IDE spaces or on a secondary display where the menu bar is hidden — it
/// surfaces one compact, non-activating pill naming the oldest wait. Pure.
package struct BeaconModel: Equatable, Sendable {
    package enum Action: Equatable, Sendable {
        /// Jump straight to the oldest blocked terminal (or cycle to the next wait).
        case jump
        /// Open the main Pulse tray popover.
        case openTray
        /// Ignore the primary wait shown in the beacon.
        case ignorePrimary
        /// Snooze notification banners for `minutes`.
        case quiet(minutes: Int)
        /// Turn off the floating beacon setting.
        case hideBeacon
    }

    package var lang: ResolvedLanguage
    package var blockedCount: Int
    /// 1-based position in the waiting queue when multiple waits exist.
    package var queueIndex: Int = 1
    package var primaryKey: SessionKey
    package var agent: AgentID
    package var project: String
    package var headline: String
    package var waitAge: String
    /// True while notification banners are snoozed (quiet mode).
    package var quiet: Bool
    /// True when shown temporarily via Settings' "Preview" button.
    package var isPreview: Bool = false
    package var accessibilityLabel: String

    /// Sample beacon shown for 5 seconds when the user clicks "Preview" in Settings
    /// (and used by `SurfaceFixtures` for QA visual regression).
    package static func preview(lang: ResolvedLanguage, blockedCount: Int = 2) -> BeaconModel {
        let agent = AgentID.claude
        let headline = L10n.waitKind(.permission, lang)
        return BeaconModel(
            lang: lang,
            blockedCount: blockedCount,
            queueIndex: 1,
            primaryKey: SessionKey(agent, "preview-beacon"),
            agent: agent,
            project: "Pulse",
            headline: headline,
            waitAge: L10n.duration(180, lang),
            quiet: false,
            isPreview: true,
            accessibilityLabel: "\(blockedCount) \(L10n.t(.waitingN, lang)), \(agent.displayName), Pulse, \(headline)"
        )
    }

    /// Whether the pill is on screen. A preview always is; otherwise only
    /// when the person turned it on, quiet mode is not snoozing
    /// interruptions, the tray is closed and something is blocked. Pure.
    package static func isVisible(
        enabled: Bool, quiet: Bool, trayOpen: Bool, fixture: Bool, anyBlocked: Bool, preview: Bool
    ) -> Bool {
        if preview { return true }
        return enabled && !quiet && !trayOpen && !fixture && anyBlocked
    }

    package static func make(
        rows: [AgentRow],
        lang: ResolvedLanguage,
        nowMs: Int64,
        quiet: Bool = false
    ) -> BeaconModel? {
        let blocked = rows.filter(\.isBlocked)
        guard let primary = blocked.first else { return nil }

        // The pill floats over every Space and over a shared screen, so it
        // never shows the ask itself (a command, a question): the session's
        // task, else what kind of wait it is. The ask is one click away.
        let baseHeadline: String
        if let task = primary.usefulTask {
            baseHeadline = task
        } else if let wait = primary.wait {
            baseHeadline = L10n.waitKind(wait.kind, lang)
        } else {
            baseHeadline = L10n.t(.needsYou, lang)
        }

        let headline = TrayRowModel.truncate(baseHeadline, 44)
        let project = TrayRowModel.truncate(primary.project, 18)
        let age: String
        if let since = primary.wait?.sinceMs, since > 0 {
            let seconds = Double(max(0, nowMs - since)) / 1000.0
            age = seconds >= 60 ? L10n.duration(seconds, lang) : ""
        } else {
            age = ""
        }

        var spoken = [
            blocked.count == 1
                ? "1 \(L10n.t(.waiting1, lang))"
                : "\(blocked.count) \(L10n.t(.waitingN, lang))",
            primary.agent.displayName,
        ]
        if !project.isEmpty { spoken.append(project) }
        spoken.append(headline)
        if !age.isEmpty { spoken.append(age) }

        return BeaconModel(
            lang: lang,
            blockedCount: blocked.count,
            primaryKey: primary.key,
            agent: primary.agent,
            project: project,
            headline: headline,
            waitAge: age,
            quiet: quiet,
            accessibilityLabel: spoken.joined(separator: ", ")
        )
    }
}
