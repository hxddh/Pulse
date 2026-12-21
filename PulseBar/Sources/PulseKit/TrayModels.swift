import Foundation

/// The tray's header as a value: one line of counts ("2 need you · 3 running"),
/// each count in its state's tone. Pure.
package struct TrayHeaderModel: Equatable {
    package struct Count: Equatable {
        package var count: Int
        package var label: String
        package var tone: Lamp
    }

    package var lang: ResolvedLanguage
    package var counts: [Count]
    package var title: String

    package static func make(counts all: TrayState.Counts, lang: ResolvedLanguage) -> TrayHeaderModel {
        func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }
        var counts: [Count] = []
        if all.blocked > 0 {
            counts.append(Count(count: all.blocked, label: t(all.blocked == 1 ? .waiting1 : .waitingN), tone: .waiting))
        }
        if all.running > 0 { counts.append(Count(count: all.running, label: t(.runningN), tone: .running)) }
        if all.stalled > 0 { counts.append(Count(count: all.stalled, label: t(.stalledN), tone: .stalled)) }
        if all.yourTurn > 0 { counts.append(Count(count: all.yourTurn, label: t(.yourTurnN), tone: .done)) }

        let title: String
        if !counts.isEmpty {
            title = ""
        } else if all.processOnly > 0 {
            title = "\(all.processOnly) \(t(.processOnlyN))"
        } else if all.recent > 0 {
            title = "\(all.recent) \(t(.recentN))"
        } else {
            // The empty state below says there are none: the header names
            // the app, never the same words twice.
            title = "Pulse"
        }
        return TrayHeaderModel(lang: lang, counts: counts, title: title)
    }
}

/// The tray's one notice: something on this Mac needs doing, with one action.
/// At most one, in priority order: setup follow-up → setup card → install
/// failure → notifications denied → notifications not asked → banner refused.
/// Pure.
package struct TrayNoticeModel: Equatable {
    package enum Kind: Equatable {
        case setup, setupDone, setupFailed, notificationsDenied, notificationsOff, bannerFailed
    }

    package enum Action: Equatable {
        case connect, dismissSetup, openHooksSettings, openNotificationSettings, enableNotifications
    }

    package var kind: Kind
    package var text: String
    package var actionTitle: String
    package var action: Action
    package var systemImage: String
    package var tone: Lamp
    package var steps: [String] = []

    package struct Input {
        package var lang: ResolvedLanguage
        package var notifyAuthorized: Bool?
        package var bannerFailed: Bool
        package var unconnected: [AgentID] = []
        package var installFailure: String = ""
        package var justConnected: [AgentID]? = nil

        package init(
            lang: ResolvedLanguage,
            notifyAuthorized: Bool? = nil,
            bannerFailed: Bool,
            unconnected: [AgentID] = [],
            installFailure: String = "",
            justConnected: [AgentID]? = nil
        ) {
            self.lang = lang
            self.notifyAuthorized = notifyAuthorized
            self.bannerFailed = bannerFailed
            self.unconnected = unconnected
            self.installFailure = installFailure
            self.justConnected = justConnected
        }
    }

    package static func unconnected(
        present: Set<AgentID>, connections: [Connection], hooks: HooksSupport.Status, nudgeOff: Bool
    ) -> [AgentID] {
        if nudgeOff || hooks.isWorking { return [] }
        if case .launcherFailed = hooks { return [] }
        return AgentID.priority.filter { agent in
            present.contains(agent) && (connections.first { $0.agent == agent }?.install ?? .notInstalled) == .notInstalled
        }
    }

    package static func installFailure(connections: [Connection], nudgeOff: Bool, lang: ResolvedLanguage) -> String {
        if nudgeOff { return "" }
        var failed: [AgentID: HooksInstaller.Failure] = [:]
        for connection in connections {
            if case .failed(let failure) = connection.install { failed[connection.agent] = failure }
        }
        return HooksSupport.failureText(failed, lang: lang)
    }

    package static func pick(_ input: Input) -> TrayNoticeModel? {
        func t(_ key: L10n.Key) -> String { L10n.t(key, input.lang) }
        func names(_ agents: [AgentID]) -> String { L10n.joinNames(agents.map(\.displayName), input.lang) }
        if let connected = input.justConnected {
            var steps: [String] = []
            if connected.contains(.codex) { steps.append(t(.setupStepCodex)) }
            steps.append(t(.setupStepRestart))
            return TrayNoticeModel(
                kind: .setupDone,
                text: String(format: t(.setupDone), names(connected)),
                actionTitle: t(.setupGotIt), action: .dismissSetup,
                systemImage: "checkmark.circle", tone: .idle, steps: steps
            )
        }
        if !input.unconnected.isEmpty {
            return TrayNoticeModel(
                kind: .setup, text: String(format: t(.setupFound), names(input.unconnected)),
                actionTitle: t(.setupConnect), action: .connect,
                systemImage: "link", tone: .idle
            )
        }
        if !input.installFailure.isEmpty {
            return TrayNoticeModel(
                kind: .setupFailed, text: input.installFailure,
                actionTitle: t(.setupFailedAction), action: .openHooksSettings,
                systemImage: "exclamationmark.triangle", tone: .stalled
            )
        }
        if input.notifyAuthorized == false {
            return TrayNoticeModel(
                kind: .notificationsDenied, text: t(.noticeNotificationsDenied),
                actionTitle: t(.openNotificationSettings), action: .openNotificationSettings,
                systemImage: "bell.slash", tone: .stalled
            )
        }
        if input.notifyAuthorized == nil {
            return TrayNoticeModel(
                kind: .notificationsOff, text: t(.noticeNotificationsOff),
                actionTitle: t(.enableNotifications), action: .enableNotifications,
                systemImage: "bell.badge", tone: .idle
            )
        }
        if input.bannerFailed {
            return TrayNoticeModel(
                kind: .bannerFailed, text: t(.waitingBannerFailed),
                actionTitle: t(.openNotificationSettings), action: .openNotificationSettings,
                systemImage: "bell.slash", tone: .stalled
            )
        }
        return nil
    }
}

/// While the tray is open its row order is frozen: rows stay put under the
/// pointer, newcomers append at the end, and leavers disappear. Pure.
package enum TrayOrder {
    package static func arrange(_ rows: [AgentRow], frozen: [SessionKey]) -> [AgentRow] {
        var position: [SessionKey: Int] = [:]
        for (index, key) in frozen.enumerated() where position[key] == nil { position[key] = index }
        let known = rows.filter { position[$0.key] != nil }
            .sorted { (position[$0.key] ?? 0) < (position[$1.key] ?? 0) }
        let newcomers = rows.filter { position[$0.key] == nil }
        return known + newcomers
    }

    package static func openList(all: [AgentRow], pinned: Set<SessionKey>, frozen: [SessionKey]) -> [AgentRow] {
        arrange(all.filter { pinned.contains($0.key) }, frozen: frozen)
            + arrange(all.filter { !pinned.contains($0.key) }, frozen: frozen)
    }

    package static func extend(_ frozen: [SessionKey], with rows: [AgentRow]) -> [SessionKey] {
        var seen = Set(frozen)
        var out = frozen
        for row in rows where seen.insert(row.key).inserted { out.append(row.key) }
        return out
    }
}

/// The tray's keyboard as a pure reducer for the single flat popover.
///
/// | key      | action                                                   |
/// | -------- | -------------------------------------------------------- |
/// | ↑ ↓      | move selection                                           |
/// | ↩        | allow safe pending decision, else jump to terminal       |
/// | ⌘↩       | always jump to terminal (yielding `.pass` if pending)    |
/// | ⌫        | deny pending decision                                    |
/// | ⌘D / ⌘⌫  | ignore the selected wait                                 |
/// | ⌘R ⌘, ⌘Q | refresh · settings · quit                                |
/// | Esc / ⌘W | close popover                                            |
package enum TrayKeys {
    package enum Key: Equatable {
        case up, down, enter, focusTerminal, deny, escape
        case dismiss
        case refresh
        case settings
        case quit
        case close
    }

    package struct State: Equatable {
        package var selected: SessionKey?

        package init(selected: SessionKey? = nil) {
            self.selected = selected
        }
    }

    package struct Row: Equatable {
        package var key: SessionKey
        package var blocked: Bool
        package var canFocus: Bool
        package var canDecideInPlace: Bool
        package var dangerous: Bool
        /// Return may allow it (`PendingDecision.quickAllow`).
        package var quickAllow: Bool
        /// The live decision this row answers: an answer names it, so a
        /// request that replaced it is never answered by a stale key.
        package var decisionID: String

        package init(
            key: SessionKey,
            blocked: Bool = false,
            canFocus: Bool = false,
            canDecideInPlace: Bool = false,
            dangerous: Bool = false,
            quickAllow: Bool? = nil,
            decisionID: String = ""
        ) {
            self.key = key
            self.blocked = blocked
            self.canFocus = canFocus
            self.canDecideInPlace = canDecideInPlace
            self.dangerous = dangerous
            self.quickAllow = (quickAllow ?? !dangerous) && !dangerous
            self.decisionID = decisionID
        }

        package init(_ row: AgentRow, decision: PendingDecision? = nil) {
            self.init(
                key: row.key,
                blocked: row.isBlocked,
                canFocus: row.canFocusTerminal,
                canDecideInPlace: decision != nil,
                dangerous: decision?.dangerous ?? false,
                quickAllow: decision?.quickAllow ?? false,
                decisionID: decision?.id ?? ""
            )
        }
    }

    package enum Effect: Equatable {
        case allow(SessionKey, id: String)
        case deny(SessionKey, id: String)
        case focus(SessionKey)
        case dismiss(SessionKey)
        case refresh
        case openSettings
        case closeTray
        case quit
    }

    package struct Outcome: Equatable {
        package var state: State
        package var effect: Effect?
        package var handled: Bool
    }

    package static func reduce(_ state: State, _ key: Key, rows: [Row]) -> Outcome {
        var next = state
        func done(_ effect: Effect? = nil) -> Outcome { Outcome(state: next, effect: effect, handled: true) }

        switch key {
        case .refresh: return done(.refresh)
        case .settings: return done(.openSettings)
        case .quit: return done(.quit)
        case .close, .escape: return done(.closeTray)
        default: break
        }

        let selected = state.selected.flatMap { key in rows.first { $0.key == key } }
        switch key {
        case .up:
            next.selected = step(from: selected?.key, by: -1, in: rows)
            return done()
        case .down:
            next.selected = step(from: selected?.key, by: 1, in: rows)
            return done()
        case .enter:
            guard let selected else { return done() }
            if selected.canDecideInPlace, selected.quickAllow {
                return done(.allow(selected.key, id: selected.decisionID))
            }
            if selected.canFocus {
                return done(.focus(selected.key))
            }
            return done()
        case .focusTerminal:
            guard let selected, selected.canFocus else { return done() }
            return done(.focus(selected.key))
        case .deny:
            guard let selected, selected.canDecideInPlace else { return done() }
            return done(.deny(selected.key, id: selected.decisionID))
        case .dismiss:
            guard let selected, selected.blocked else { return done() }
            return done(.dismiss(selected.key))
        case .escape, .refresh, .settings, .quit, .close:
            return done()
        }
    }

    package static func normalize(_ state: State, rows: [Row]) -> State {
        var next = state
        if let selected = state.selected, !rows.contains(where: { $0.key == selected }) {
            next.selected = rows.first?.key
        }
        return next
    }

    private static func step(from key: SessionKey?, by delta: Int, in rows: [Row]) -> SessionKey? {
        guard !rows.isEmpty else { return key }
        guard let key, let index = rows.firstIndex(where: { $0.key == key }) else {
            return delta > 0 ? rows.first?.key : rows.last?.key
        }
        return rows[min(max(index + delta, 0), rows.count - 1)].key
    }

    package static func key(keyCode: UInt16, characters: String, command: Bool) -> Key? {
        if command {
            if keyCode == 36 || keyCode == 76 { return .focusTerminal }
            if keyCode == 51 { return .dismiss }
            switch characters.lowercased() {
            case "r": return .refresh
            case ",": return .settings
            case "q": return .quit
            case "w": return .close
            case "d": return .dismiss
            default: return nil
            }
        }
        switch keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 51: return .deny
        case 125: return .down
        case 126: return .up
        default: return nil
        }
    }
}

/// What a response to a macOS notification banner asks for. Pure.
package enum BannerIntent: Equatable {
    case allow
    case deny
    case go
    case ignore
    case nothing

    package static let allowActionID = "pulse.allow"
    package static let denyActionID = "pulse.deny"
    package static let goActionID = "pulse.focus"
    package static let ignoreActionID = "pulse.ignore"

    package static func decide(actionID: String, dismissActionID: String) -> BannerIntent {
        switch actionID {
        case allowActionID: return .allow
        case denyActionID: return .deny
        case ignoreActionID: return .ignore
        case dismissActionID: return .nothing
        default: return .go
        }
    }

    package static func ignoreTarget(rowKey: String, rows: [AgentRow]) -> AgentRow? {
        guard !rowKey.isEmpty else { return nil }
        return rows.first { $0.key.description == rowKey && $0.isBlocked }
    }
}

/// Where a click on a notification banner goes: to the popover when a live
/// decision needs full inspection, to the terminal when it can be focused,
/// else to the tray. Pure.
package enum BannerRoute: Equatable {
    case terminal
    case tray

    package static func target(in rows: [AgentRow], idRaw: String, session: String, rowKey: String) -> AgentRow? {
        if !rowKey.isEmpty, let row = rows.first(where: { $0.key.description == rowKey }) {
            return row
        }
        let agent = Agents.agent(named: idRaw)
        if !session.isEmpty {
            let sameAgent = rows.filter { !$0.session.isEmpty && (agent == nil || $0.agent == agent) }
            if let exact = sameAgent.first(where: { $0.session == session }) { return exact }
            let prefixed = sameAgent.filter {
                session.hasPrefix($0.session) || $0.session.hasPrefix(session)
            }
            if prefixed.count == 1 { return prefixed[0] }
        }
        guard let agent else { return nil }
        let own = rows.filter { $0.agent == agent }
        return own.first(where: \.isBlocked) ?? own.first
    }

    package static func decide(target: SessionKey?, focused: Bool) -> BannerRoute {
        guard target != nil else { return .tray }
        return focused ? .terminal : .tray
    }
}

/// The global shortcut's chord.
package enum ShortcutChoice: String, CaseIterable, Sendable, Codable {
    case controlOptionCommandP
    case optionCommandP
    case controlOptionSpace

    package static let `default` = ShortcutChoice.controlOptionCommandP

    package var display: String {
        switch self {
        case .controlOptionCommandP: return "⌃⌥⌘P"
        case .optionCommandP: return "⌥⌘P"
        case .controlOptionSpace: return "⌃⌥Space"
        }
    }
}

/// VoiceOver announcement when the number of blocked sessions rises. Pure.
package enum WaitAnnouncement {
    package static func text(previousBlocked: Int?, rows: [AgentRow], lang: ResolvedLanguage) -> String? {
        let blocked = rows.filter(\.isBlocked)
        guard let previousBlocked, blocked.count > previousBlocked else { return nil }
        guard let newest = blocked.max(by: { ($0.wait?.sinceMs ?? 0) < ($1.wait?.sinceMs ?? 0) }) else {
            return nil
        }
        let ask = (newest.wait?.ask ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ask.isEmpty {
            return String(format: L10n.t(.a11yNewWaitNoAsk, lang), newest.agent.displayName)
        }
        return String(format: L10n.t(.a11yNewWait, lang), newest.agent.displayName, ask)
    }
}

/// What macOS says about Pulse sending Apple Events to a terminal.
package enum AutomationState: String, Equatable, Sendable {
    case allowed
    case denied
    case notAsked
    case notRunning
    case unknown
}
