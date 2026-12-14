import Foundation

/// What a scan's Waiting rows mean for notification delivery — as a value.
///
/// Which rows qualify and whether the rate limit allows a banner now — one
/// banner per wait, never a summary: this planner is fed only facts, and
/// `WaitNotifier` carries out the plan it returns, so the rules are testable
/// without a store.
package struct WaitingDelivery: Equatable {
    package enum Plan: Equatable {
        /// No row qualifies.
        case nothing
        /// Rate-limited: queue these and try again after `retryAfterMs`.
        case hold([AgentRow], retryAfterMs: Int64)
        /// Post `first` now; queue `later` — at most one banner per
        /// `minimumIntervalMs`, even when one scan finds several waits.
        case post(AgentRow, later: [AgentRow])
    }
    /// Never re-arm a retry sooner than this.
    package static let minimumRetryMs: Int64 = 250

    /// Row keys whose active Waiting event the user already ignored.
    package var acknowledged: Set<SessionKey>
    /// Row keys Notification Center has not answered for yet.
    package var inFlight: Set<SessionKey>
    /// `WaitLedger.canDeliver` for this instant.
    package var canDeliverNow: Bool
    package var msSinceLastNotification: Int64
    package var minimumIntervalMs: Int64
    /// Row keys whose in-front hold is over (`WaitLedger.frontDueKeys`).
    package var frontDue: Set<SessionKey> = []

    package init(
        acknowledged: Set<SessionKey>,
        inFlight: Set<SessionKey>,
        canDeliverNow: Bool,
        msSinceLastNotification: Int64,
        minimumIntervalMs: Int64,
        frontDue: Set<SessionKey> = []
    ) {
        self.acknowledged = acknowledged
        self.inFlight = inFlight
        self.canDeliverNow = canDeliverNow
        self.msSinceLastNotification = msSinceLastNotification
        self.minimumIntervalMs = minimumIntervalMs
        self.frontDue = frontDue
    }

    package func plan(_ rows: [AgentRow]) -> Plan {
        let eligible = rows.filter { row in
            row.isBlocked
                && (row.wait?.inFront != true || frontDue.contains(row.key))
                && !acknowledged.contains(row.key)
                && !inFlight.contains(row.key)
        }
        var seen = Set<SessionKey>()
        let candidates = eligible.filter { seen.insert($0.key).inserted }
        guard let first = candidates.first else { return .nothing }
        guard canDeliverNow else {
            return .hold(
                candidates,
                retryAfterMs: max(minimumIntervalMs - msSinceLastNotification, Self.minimumRetryMs)
            )
        }
        return .post(first, later: Array(candidates.dropFirst()))
    }

    // MARK: - The deferred banner

    /// How long a wait raised in front of the person is left to them before
    /// it may have a banner when the app leaves the front.
    package static let deferAfterMs: Int64 = 30_000
    /// How long an unanswered wait raised "in front" stays quiet before Pulse
    /// assumes it is in another tab of the same terminal and delivers its
    /// banner anyway.
    package static let frontEscalationMs: Int64 = 90_000

    package static func deferred(rows: [AgentRow], ledger: WaitLedger, nowMs: Int64) -> [AgentRow] {
        rows.filter { row in
            guard let wait = row.wait, wait.inFront,
                  let open = ledger.waits[row.key],
                  open.announce, !open.frontDue, !open.notified, !open.dismissed
            else { return false }
            let since = wait.sinceMs > 0 ? wait.sinceMs : open.seenMs
            return since > 0 && nowMs - since >= deferAfterMs
        }
    }

    package static func escalatedFront(rows: [AgentRow], ledger: WaitLedger, nowMs: Int64) -> [AgentRow] {
        rows.filter { row in
            guard let wait = row.wait, wait.inFront,
                  let open = ledger.waits[row.key],
                  open.announce, !open.frontDue, !open.notified, !open.dismissed
            else { return false }
            let since = wait.sinceMs > 0 ? wait.sinceMs : open.seenMs
            return since > 0 && nowMs - since >= frontEscalationMs
        }
    }
}

/// One "needs you" banner's words, as a value. Pure.
package struct WaitingBanner: Equatable {
    package var title: String
    package var subtitle: String
    package var body: String
    package var threadID: String

    /// Notification Center's group for one session's banners.
    package static func thread(_ key: SessionKey) -> String { "pulse.waiting." + key.description }

    package static func make(
        _ row: AgentRow,
        decision: PendingDecision? = nil,
        lang: ResolvedLanguage
    ) -> WaitingBanner {
        let project = row.project
        let title = project.isEmpty ? row.agent.displayName : "\(row.agent.displayName) · \(project)"
        let task = row.usefulTask.map { clip($0) } ?? ""
        if let decision, decision.canBannerAllow {
            // Untruncated short command: show the exact text the user is approving.
            return WaitingBanner(title: title, subtitle: task, body: decision.fullText, threadID: thread(row.key))
        }
        return WaitingBanner(title: title, subtitle: task, body: body(row, lang: lang), threadID: thread(row.key))
    }

    /// `Asked permission · Bash: npm test` — the wait and the ask; the reason
    /// alone when the agent did not say.
    package static func body(_ row: AgentRow, lang: ResolvedLanguage) -> String {
        var bits = [row.wait.map { L10n.waitKind($0.kind, lang) } ?? L10n.t(.needsYou, lang)]
        let ask = (row.wait?.ask ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !ask.isEmpty { bits.append(clip(ask)) }
        return bits.joined(separator: " · ")
    }

    private static func clip(_ text: String) -> String {
        text.count > 120 ? String(text.prefix(119)) + "…" : text
    }
}
