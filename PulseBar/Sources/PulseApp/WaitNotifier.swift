import Foundation
import AppKit

/// The "needs you" banner: what to post and when. Not observed — no view
/// reads it.
///
/// The projection reports Waiting edges (`TrayState.newlyBlocked`);
/// `WaitingDelivery` decides which rows get a banner; this class carries the
/// plan out through `PulseNotify`, rate limits it, keeps an owed banner owed
/// until it is accepted or its wait resolves (`WaitLedger`, in memory),
/// withdraws it when its wait is answered, dismissed or ends, and sends a
/// banner click back to the row that raised it — or to the tray, when that
/// wait is gone.
@MainActor
final class WaitNotifier {
    /// The model this notifier reads settings and rows from. Weak: the model
    /// owns the notifier.
    weak var model: StatusStore?

    /// One interruption per short window keeps a burst of parallel approvals
    /// useful without turning Notification Center into a stream of duplicates.
    static let minimumIntervalMs: Int64 = 3_000

    /// Every open wait and what its banner owes — in memory only.
    private(set) var ledger = WaitLedger()
    private var deliveryTask: Task<Void, Never>?
    /// Notification Center accepts requests asynchronously. Keep the event
    /// in-flight until its callback arrives so a fast follow-up scan cannot
    /// post a duplicate or mark a failed request as delivered.
    private(set) var inFlight: Set<SessionKey> = []
    /// Banner counts since launch, for the report (`Vitals`): accepted,
    /// refused, withdrawn, held during quiet mode. In memory only.
    private(set) var bannersPosted = 0
    private(set) var bannersRefused = 0
    private(set) var bannersWithdrawn = 0
    private(set) var quietHeld = 0
    /// Sessions that currently have a delivered "Done" banner in Notification
    /// Center — withdrawn as soon as the session moves on, is seen, or leaves.
    private(set) var doneBannerKeys: Set<SessionKey> = []
    /// Turn-done banners waiting behind the rate limit (deduplicated by key,
    /// FIFO) so parallel completions never blast Notification Center at once.
    private(set) var doneQueue: [(row: AgentRow, facts: SessionFacts)] = []
    private var doneDeliveryTask: Task<Void, Never>?
    /// Is this blocked row's app in front now? nil: cannot tell (no pid, a
    /// detached tmux chain). Asked only of a wait raised in front, once it
    /// is `WaitingDelivery.deferAfterMs` old. Tests replace it.
    var promptInFront: (AgentRow) -> Bool? = { row in
        guard row.pid > 1 else { return nil }
        return PromptVisibility.promptIsFrontmost(selfPID: row.pid)
    }

    // MARK: - Lifecycle

    /// Register the banner's button and learn whether macOS lets Pulse
    /// notify. Never asks — asking is an explicit Settings action.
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

    // MARK: - A scan landed

    /// Notification policy for one projection; the projection only reports
    /// the edges. `baseline`: the event log has not been read since
    /// launch (or this is the projection of that first read) — its waits
    /// were raised before Pulse was watching and get no banner.
    func scanLanded(_ state: TrayState, nowMs: Int64, baseline: Bool) {
        withdraw(ledger.reconcile(
            rows: state.rows, edges: Set(state.newlyBlocked.map(\.key)), nowMs: nowMs, baseline: baseline
        ))
        // Withdraw any "Done" banner whose session started working again,
        // became blocked, was marked seen, or left the list.
        if !doneBannerKeys.isEmpty || !doneQueue.isEmpty {
            let activeTurnKeys = Set(state.rows.filter(\.isYourTurn).map(\.key))
            doneQueue.removeAll { !activeTurnKeys.contains($0.row.key) }
            let staleDone = doneBannerKeys.subtracting(activeTurnKeys)
            if !staleDone.isEmpty {
                doneBannerKeys.subtract(staleDone)
                withdraw(Set(staleDone.map(TurnWatch.bannerID)))
            }
        }
        guard !baseline, let model else { return }
        // Two-tier hold for waits raised while their terminal app was in front:
        // 1. After 30s (`deferAfterMs`), fire as soon as the app leaves the front.
        // 2. After 90s (`frontEscalationMs`), fire unconditionally — an unanswered
        //    90s prompt is almost certainly in another tab of the same terminal.
        let escalated = WaitingDelivery.escalatedFront(rows: state.rows, ledger: ledger, nowMs: nowMs)
        let escalatedKeys = Set(escalated.map(\.key))
        let leftFront = WaitingDelivery.deferred(rows: state.rows, ledger: ledger, nowMs: nowMs)
            .filter { !escalatedKeys.contains($0.key) && promptInFront($0) != true }
        let due = leftFront + escalated
        for row in due { ledger.markFrontDue(row.key) }
        // A wait raised in front of the person is not owed a banner until
        // its hold is over (`due`).
        // A muted agent's wait is in the lamp and the tray, never a banner.
        let edges = (state.newlyBlocked.filter { $0.wait?.inFront != true } + due)
            .filter { !model.settings.isMuted($0.agent) }
        // Quiet mode snoozes banners while keeping the menu-bar lamp red —
        // queue any new edge so waits still open when quiet mode ends catch up
        // automatically instead of being silently lost.
        if model.settings.isQuiet(at: nowMs) {
            for waiting in edges { ledger.markQueued(waiting.key) }
            quietHeld += edges.count
            return
        }
        // Owed banners are rebuilt from this projection's rows: a wait that
        // resolved has no open record, so it can neither linger in a queue
        // nor bring back a banner for a prompt that is gone.
        let queued = Self.queuedDeliveryRows(queued: ledger.queuedKeys, rows: state.rows)
        if model.notifyAuthorized == true {
            post(Self.waitingDeliveryRows(edges: edges, queued: queued))
        } else {
            // Permission resolution is asynchronous, and a denied permission
            // may be allowed later in System Settings: keep every edge owed
            // until the callback arrives instead of dropping the only
            // interruption for a just-started session.
            for waiting in edges { ledger.markQueued(waiting.key) }
        }
    }

    /// The person ignored the row's wait: no banner for it, and the one
    /// it had goes.
    func dismissed(_ key: SessionKey) {
        withdraw(ledger.dismiss(key))
    }

    /// How banners leave Notification Center. Tests replace it to see which
    /// ids are withdrawn.
    var withdrawBanners: ([String]) -> Void = { PulseNotify.withdraw(ids: $0) }

    /// How waiting banners are handed to Notification Center. Tests replace it
    /// to observe exact delivery without a `.app` bundle.
    var deliverWaitingBanner: (
        _ id: String,
        _ banner: WaitingBanner,
        _ waiting: AgentRow,
        _ sound: NotificationSound,
        _ completion: @escaping (Bool) -> Void
    ) -> Void = { id, banner, waiting, sound, completion in
        PulseNotify.postWaiting(
            id: id,
            banner: banner,
            agent: waiting.agent.rawValue,
            session: waiting.session,
            rowKey: waiting.key.description,
            kind: .waiting,
            sound: sound,
            completion: completion
        )
    }

    /// Take these banners out of Notification Center — delivered or still
    /// pending.
    private func withdraw(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        withdrawBanners(ids.sorted())
        bannersWithdrawn += ids.count
        DebugLog.write("waiting banners withdrawn n=\(ids.count)")
    }

    // MARK: - Posting

    /// Deliver one actionable notification per Waiting session, one at a
    /// time: a scan that finds several waits posts the first and queues the
    /// rest behind the interval.
    /// When the last banner was handed to Notification Center — the rate
    /// limit counts from here, before the request is answered.
    private var lastPostMs: Int64 = 0

    func post(_ rows: [AgentRow]) {
        guard let model, model.notifyAuthorized == true else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard !model.settings.isQuiet(at: nowMs) else { return }
        // The decision is `WaitingDelivery`; this method carries it out.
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
            // The rest wait their turn: one banner per interval.
            for waiting in later { ledger.markQueued(waiting.key) }
            if !later.isEmpty { scheduleDelivery(afterMs: Self.minimumIntervalMs) }
            candidates = [first]
        }
        lastPostMs = nowMs

        for waiting in candidates {
            inFlight.insert(waiting.key)
            let id = WaitLedger.bannerID(waiting.key)
            deliverWaitingBanner(
                id,
                WaitingBanner.make(waiting, lang: model.lang),
                waiting,
                model.settings.notificationSound
            ) { [weak self] success in
                // Each request owns one wait; commit it on its own so
                // one rejected request never hides the others.
                self?.finishDelivery(key: waiting.key, bannerID: id, success: success)
            }
        }
    }

    /// The one banner a watched or opt-in session's finished turn was asked for
    /// (`TurnWatch`). Uses its own category (Go only, no Ignore), respects
    /// quiet mode and the rate limit, and is withdrawn once the session moves
    /// on or is marked seen.
    func postTurnDone(_ row: AgentRow, facts: SessionFacts = .empty) {
        guard let model, model.notifyAuthorized == true else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard !model.settings.isQuiet(at: nowMs) else { return }
        if lastPostMs > 0, nowMs - lastPostMs < Self.minimumIntervalMs {
            enqueueDone(row, facts: facts, retryAfterMs: Self.minimumIntervalMs - (nowMs - lastPostMs))
            return
        }
        deliverTurnDone(row, facts: facts, nowMs: nowMs)
    }

    private func enqueueDone(_ row: AgentRow, facts: SessionFacts, retryAfterMs: Int64) {
        if let idx = doneQueue.firstIndex(where: { $0.row.key == row.key }) {
            doneQueue[idx] = (row, facts)
        } else {
            doneQueue.append((row, facts))
        }
        scheduleDoneDelivery(afterMs: retryAfterMs)
    }

    private func scheduleDoneDelivery(afterMs: Int64) {
        doneDeliveryTask?.cancel()
        doneDeliveryTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(250, afterMs)) * 1_000_000
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.doneDeliveryTask = nil
            self.flushDoneQueue()
        }
    }

    private func flushDoneQueue() {
        guard let model, model.notifyAuthorized == true, !doneQueue.isEmpty else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if model.settings.isQuiet(at: nowMs) {
            doneQueue.removeAll()
            return
        }
        if lastPostMs > 0, nowMs - lastPostMs < Self.minimumIntervalMs {
            scheduleDoneDelivery(afterMs: Self.minimumIntervalMs - (nowMs - lastPostMs))
            return
        }
        let next = doneQueue.removeFirst()
        deliverTurnDone(next.row, facts: next.facts, nowMs: nowMs)
        if !doneQueue.isEmpty {
            scheduleDoneDelivery(afterMs: Self.minimumIntervalMs)
        }
    }

    private func deliverTurnDone(_ row: AgentRow, facts: SessionFacts, nowMs: Int64) {
        guard let model else { return }
        lastPostMs = nowMs
        doneBannerKeys.insert(row.key)
        PulseNotify.postWaiting(
            id: TurnWatch.bannerID(row.key),
            banner: TurnWatch.banner(row, facts: facts, lang: model.lang),
            agent: row.agent.rawValue,
            session: row.session,
            rowKey: row.key.description,
            kind: .done,
            sound: model.settings.notificationSound
        )
        DebugLog.write("turn done banner key=\(DebugLog.key(row.key.description))")
    }

    /// Withdraw a delivered turn-done banner when the person looks at it.
    func withdrawTurnDone(_ key: SessionKey) {
        doneQueue.removeAll { $0.row.key == key }
        guard doneBannerKeys.remove(key) != nil else { return }
        withdraw([TurnWatch.bannerID(key)])
    }

    /// Commit the banner only once Notification Center has said whether it
    /// accepted the request; a refused one stays owed and is retried. Tests
    /// call it as Notification Center would.
    func finishDelivery(key: SessionKey, bannerID: String, success: Bool) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        inFlight.remove(key)
        // A banner Notification Center refused is said in the tray, not
        // only in debug.log; the next accepted one clears it.
        model?.land(\.waitingBannerFailed, !success)
        if success { bannersPosted += 1 } else { bannersRefused += 1 }
        if success {
            // Answered while the request was in flight: it goes as it came.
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

    /// Authorization may become known after the scan that observed a new
    /// Waiting edge. Flush only rows that are still waiting; a resolved prompt
    /// should not reappear as a stale notification when the user returns from
    /// System Settings.
    func deliverPendingIfPossible() {
        guard let model, model.notifyAuthorized == true else { return }
        let rows = Self.queuedDeliveryRows(queued: ledger.queuedKeys, rows: model.rows)
        guard !rows.isEmpty else { return }
        post(rows)
    }

    // MARK: - Delivery rows (pure)

    /// Index rows by their key, keeping the first of any pair that collides.
    ///
    /// `Dictionary(uniqueKeysWithValues:)` **traps** on a duplicate key, and
    /// this one already crashed the menu bar once — the failure mode is the
    /// app disappearing from the menu bar rather than a wrong pixel.
    nonisolated static func byRowKey(_ rows: [AgentRow]) -> [SessionKey: AgentRow] {
        Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The rows whose banner is still owed, taken from *this* scan.
    /// The queue used to hold frozen copies of rows and filter them by
    /// `row.waiting` — always true on a copy made while it waited — so a wait
    /// that had resolved could still get its banner, and the queue grew with
    /// every session that ever waited unannounced. Only a key that is
    /// waiting now, in a current row, qualifies.
    nonisolated static func queuedDeliveryRows(
        queued: Set<SessionKey>,
        rows: [AgentRow]
    ) -> [AgentRow] {
        guard !queued.isEmpty else { return [] }
        return Array(byRowKey(rows.filter { row in
            row.isBlocked && queued.contains(row.key)
        }).values)
    }

    /// One delivery row per Waiting session, fresh edge preferred.
    ///
    /// A row can legitimately be in both lists: an edge queued while
    /// notification authorization was still unresolved, then re-emitted as a
    /// new wait once the agent cleared and asked again. The previous inline
    /// `Dictionary(uniqueKeysWithValues:)` **trapped** on that duplicate key.
    nonisolated static func waitingDeliveryRows(
        edges: [AgentRow],
        queued: [AgentRow]
    ) -> [AgentRow] {
        Array(
            Dictionary(
                (edges + queued).map { ($0.key, $0) },
                uniquingKeysWith: { fresh, _ in fresh }
            ).values
        )
    }

    // MARK: - Banner copy

    /// `Claude · Pulse` — who and where, so the banner is actionable at a glance.
    func notificationTitle(_ row: AgentRow) -> String {
        WaitingBanner.make(row, lang: model?.lang ?? .system).title
    }

    /// `Permission · Approve shell command` — the reason, not just "Needs you".
    func notificationBody(_ row: AgentRow) -> String {
        WaitingBanner.body(row, lang: model?.lang ?? .system)
    }

    // MARK: - Clicks

    /// A banner (or its Go button) was clicked:
    /// - for a waiting banner: go to its wait when it is still open; when it
    ///   was answered, ignored or ended meanwhile, open the tray instead;
    /// - for a turn-done banner: go to the session if its row still exists,
    ///   otherwise open the tray.
    func handleBannerClick(agent: String, session: String, rowKey: String, kind: String = PulseNotify.BannerKind.waiting.rawValue) {
        guard let model else { return }
        if kind == PulseNotify.BannerKind.done.rawValue {
            if let row = model.rows.first(where: { $0.key.description == rowKey }) {
                withdrawTurnDone(row.key)
                model.focusAgent(idRaw: agent, session: session, rowKey: rowKey)
            } else {
                model.requestTrayReveal()
            }
            return
        }
        if ledger.isOpen(rowKey: rowKey) {
            model.focusAgent(idRaw: agent, session: session, rowKey: rowKey)
        } else {
            model.requestTrayReveal()
        }
    }

    /// The banner's "Ignore": its wait, when still open, is ignored exactly
    /// as the tray's ⌘D ignores it (`StatusStore.dismissWaiting`: Pulse's
    /// own `dismiss` line, and the banner withdrawn). Never an
    /// answer to the agent — its prompt still waits in the vendor's own
    /// window.
    func handleBannerIgnore(rowKey: String) {
        guard let model else { return }
        let target = BannerIntent.ignoreTarget(rowKey: rowKey, rows: model.rows)
        if let target { model.dismissWaiting(target) }
        DebugLog.write("banner ignore n=\(target == nil ? 0 : 1)")
    }
}
