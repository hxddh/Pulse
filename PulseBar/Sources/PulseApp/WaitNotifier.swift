import AppKit
import Foundation

/// The "needs you" banner: what to post and when. Not observed — no view reads it.
@MainActor
final class WaitNotifier {
    weak var model: StatusStore?

    static let minimumIntervalMs: Int64 = 3_000

    private(set) var ledger = WaitLedger()
    private var deliveryTask: Task<Void, Never>?
    private(set) var inFlight: Set<SessionKey> = []
    private(set) var bannersPosted = 0
    private(set) var bannersRefused = 0
    private(set) var bannersWithdrawn = 0
    private(set) var quietHeld = 0

    var promptInFront: (AgentRow) -> Bool? = { row in
        guard row.pid > 1 else { return nil }
        return PromptVisibility.promptIsFrontmost(selfPID: row.pid)
    }

    func start() {
        guard let model else { return }
        PulseNotify.registerCategories(lang: model.lang)
        PulseNotify.configure { [weak self] granted in
            Task { @MainActor in
                self?.model?.land(\.notifyAuthorized, granted)
                self?.deliverPendingIfPossible()
                DebugLog.write("notify authorization granted=\(String(describing: granted))")
            }
        }
    }

    func scanLanded(_ state: TrayState, nowMs: Int64, baseline: Bool) {
        withdraw(ledger.reconcile(
            rows: state.rows, edges: Set(state.newlyBlocked.map(\.key)), nowMs: nowMs, baseline: baseline
        ))
        guard !baseline, let model else { return }
        let escalated = WaitingDelivery.escalatedFront(rows: state.rows, ledger: ledger, nowMs: nowMs)
        let escalatedKeys = Set(escalated.map(\.key))
        let leftFront = WaitingDelivery.deferred(rows: state.rows, ledger: ledger, nowMs: nowMs)
            .filter { !escalatedKeys.contains($0.key) && promptInFront($0) != true }
        let due = leftFront + escalated
        for row in due { ledger.markFrontDue(row.key) }
        let edges = state.newlyBlocked.filter { $0.wait?.inFront != true } + due
        if model.settings.isQuiet(at: nowMs) {
            for waiting in edges { ledger.markQueued(waiting.key) }
            quietHeld += edges.count
            return
        }
        let queued = Self.queuedDeliveryRows(queued: ledger.queuedKeys, rows: state.rows)
        if model.notifyAuthorized == true {
            post(Self.waitingDeliveryRows(edges: edges, queued: queued))
        } else {
            for waiting in edges { ledger.markQueued(waiting.key) }
        }
    }

    func dismissed(_ key: SessionKey) {
        withdraw(ledger.dismiss(key))
    }

    var withdrawBanners: ([String]) -> Void = { PulseNotify.withdraw(ids: $0) }

    var deliverWaitingBanner: (
        _ id: String,
        _ banner: WaitingBanner,
        _ waiting: AgentRow,
        _ allowDecisionID: String?,
        _ completion: @escaping (Bool) -> Void
    ) -> Void = { id, banner, waiting, allowDecisionID, completion in
        PulseNotify.postWaiting(
            id: id,
            banner: banner,
            agent: waiting.agent.rawValue,
            session: waiting.session,
            rowKey: waiting.key.description,
            allowDecisionID: allowDecisionID,
            completion: completion
        )
    }

    private func withdraw(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        withdrawBanners(ids.sorted())
        bannersWithdrawn += ids.count
        DebugLog.write("waiting banners withdrawn n=\(ids.count)")
    }

    private var lastPostMs: Int64 = 0

    func post(_ rows: [AgentRow]) {
        guard let model, model.notifyAuthorized == true else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard !model.settings.isQuiet(at: nowMs) else { return }
        let delivery = WaitingDelivery(
            acknowledged: ledger.dismissedKeys,
            inFlight: inFlight,
            canDeliverNow: ledger.canDeliver(nowMs: nowMs, minimumIntervalMs: Self.minimumIntervalMs)
                && (lastPostMs == 0 || nowMs - lastPostMs >= Self.minimumIntervalMs),
            msSinceLastNotification: nowMs - max(ledger.lastNotificationMs, lastPostMs),
            minimumIntervalMs: Self.minimumIntervalMs,
            frontDue: ledger.frontDueKeys
        )
        let candidates: [AgentRow]
        switch delivery.plan(rows) {
        case .nothing:
            return
        case .hold(let held, let retryAfterMs):
            for waiting in held { ledger.markQueued(waiting.key) }
            scheduleDelivery(afterMs: retryAfterMs)
            return
        case .post(let first, let later):
            for waiting in later { ledger.markQueued(waiting.key) }
            if !later.isEmpty { scheduleDelivery(afterMs: Self.minimumIntervalMs) }
            candidates = [first]
        }
        lastPostMs = nowMs

        for waiting in candidates {
            inFlight.insert(waiting.key)
            let id = WaitLedger.bannerID(waiting.key)
            let decision = model.pendingDecisions[waiting.key]
            // The banner's Allow/Deny names this one request: a later request
            // on the same session must never be answered by an older banner.
            let allowDecisionID = decision?.canBannerAllow == true ? decision?.id : nil
            deliverWaitingBanner(
                id,
                WaitingBanner.make(waiting, decision: decision, lang: model.lang),
                waiting,
                allowDecisionID
            ) { [weak self] success in
                self?.finishDelivery(key: waiting.key, bannerID: id, success: success)
            }
        }
    }

    func finishDelivery(key: SessionKey, bannerID: String, success: Bool) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        inFlight.remove(key)
        model?.land(\.waitingBannerFailed, !success)
        if success { bannersPosted += 1 } else { bannersRefused += 1 }
        if success {
            withdraw(ledger.markNotified(key, nowMs: nowMs, bannerID: bannerID))
        } else {
            ledger.markQueued(key)
            DebugLog.write("waiting notification requeued key=\(DebugLog.key(key.description))")
            scheduleDelivery(afterMs: Self.minimumIntervalMs)
        }
    }

    private func scheduleDelivery(afterMs: Int64) {
        deliveryTask?.cancel()
        deliveryTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(250, afterMs)) * 1_000_000
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.deliveryTask = nil
            self.deliverPendingIfPossible()
        }
    }

    func deliverPendingIfPossible() {
        guard let model, model.notifyAuthorized == true else { return }
        let rows = Self.queuedDeliveryRows(queued: ledger.queuedKeys, rows: model.rows)
        guard !rows.isEmpty else { return }
        post(rows)
    }

    nonisolated static func byRowKey(_ rows: [AgentRow]) -> [SessionKey: AgentRow] {
        Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    nonisolated static func queuedDeliveryRows(queued: Set<SessionKey>, rows: [AgentRow]) -> [AgentRow] {
        guard !queued.isEmpty else { return [] }
        return Array(byRowKey(rows.filter { row in
            row.isBlocked && queued.contains(row.key)
        }).values)
    }

    nonisolated static func waitingDeliveryRows(edges: [AgentRow], queued: [AgentRow]) -> [AgentRow] {
        Array(
            Dictionary(
                (edges + queued).map { ($0.key, $0) },
                uniquingKeysWith: { fresh, _ in fresh }
            ).values
        )
    }

    func notificationTitle(_ row: AgentRow) -> String {
        WaitingBanner.make(row, lang: model?.lang ?? .system).title
    }

    func notificationBody(_ row: AgentRow) -> String {
        WaitingBanner.body(row, lang: model?.lang ?? .system)
    }

    func handleBannerClick(agent: String, session: String, rowKey: String) {
        guard let model else { return }
        if let row = model.rows.first(where: { $0.key.description == rowKey }),
           model.pendingDecisions[row.key] != nil {
            // Live in-place decision: open the popover to inspect the full command
            // instead of yanking focus to the terminal.
            model.requestTrayReveal(key: row.key)
            return
        }
        if ledger.isOpen(rowKey: rowKey) {
            model.focusAgent(idRaw: agent, session: session, rowKey: rowKey)
        } else {
            model.requestTrayReveal()
        }
    }

    /// A banner's Allow/Deny answers only the request it showed, and only
    /// while that request still qualifies; otherwise the tray opens on the
    /// session so the person sees what is pending now.
    func handleBannerDecision(rowKey: String, decisionID: String, verdict: DecisionVerdict) {
        guard let model else { return }
        guard let entry = model.pendingDecisions.first(where: { $0.key.description == rowKey }) else {
            // The request was handed back to the terminal (a timeout, the
            // terminal came to the front): the answer belongs there now —
            // show the person where, never a button that does nothing.
            DebugLog.write("banner decision with nothing pending; tray opened")
            model.requestTrayReveal(key: model.rows.first(where: { $0.key.description == rowKey })?.key)
            return
        }
        let key = entry.key
        let pending = entry.value
        guard !decisionID.isEmpty, pending.id == decisionID, pending.canBannerAllow else {
            DebugLog.write("banner decision stale; tray opened")
            model.requestTrayReveal(key: key)
            return
        }
        model.resolveDecision(for: key, id: decisionID, verdict: verdict)
    }

    func handleBannerIgnore(rowKey: String) {
        guard let model else { return }
        let target = BannerIntent.ignoreTarget(rowKey: rowKey, rows: model.rows)
        if let target { model.dismissWaiting(target) }
        DebugLog.write("banner ignore n=\(target == nil ? 0 : 1)")
    }
}
