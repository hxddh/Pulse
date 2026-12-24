import AppKit
import Foundation

/// The banners: "needs you" (`WaitLedger`) and results (`ResultLedger`) —
/// what to post and when. Not observed — no view reads it.
@MainActor
final class WaitNotifier {
    weak var model: StatusStore?

    static let minimumIntervalMs: Int64 = 3_000

    private(set) var ledger = WaitLedger()
    private(set) var results = ResultLedger()
    private var deliveryTask: Task<Void, Never>?
    private var resultTask: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    /// The look at what is in front, two seconds after an app came forward.
    private(set) var frontCheck: Task<Void, Never>?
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
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.appCameForward() }
        }
    }

    func scanLanded(_ state: TrayState, nowMs: Int64, baseline: Bool) {
        withdraw(ledger.reconcile(
            rows: state.rows, edges: Set(state.newlyBlocked.map(\.key)), nowMs: nowMs, baseline: baseline
        ))
        guard let model else { return }
        withdraw(results.reconcile(rows: state.rows, nowMs: nowMs, silent: baseline || resultsAreSilent) { model.facts(for: $0) })
        scheduleResults(nowMs: nowMs)
        guard !baseline else { return }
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
        _ completion: @escaping (Bool) -> Void
    ) -> Void = { id, banner, waiting, completion in
        PulseNotify.postWaiting(
            id: id,
            banner: banner,
            agent: waiting.agent.rawValue,
            session: waiting.session,
            rowKey: waiting.key.description,
            completion: completion
        )
    }

    private func withdraw(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        withdrawBanners(ids.sorted())
        bannersWithdrawn += ids.count
        DebugLog.write("banners withdrawn n=\(ids.count)")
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
            deliverWaitingBanner(
                id,
                WaitingBanner.make(waiting, lang: model.lang),
                waiting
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
        scheduleResults(nowMs: ScanEngine.nowMs())
        let rows = Self.queuedDeliveryRows(queued: ledger.queuedKeys, rows: model.rows)
        guard !rows.isEmpty else { return }
        post(rows)
    }

    // MARK: - Results

    var deliverResultBanner: (_ banner: ResultBanner, _ completion: @escaping (Bool) -> Void) -> Void = { banner, completion in
        PulseNotify.postResult(banner, completion: completion)
    }

    /// No result banner now: turned off, or the tray is open and the results
    /// in it are being looked at.
    private var resultsAreSilent: Bool {
        model?.settings.resultBanners != true || StatusItemController.shared?.isTrayShown == true
    }

    /// Arms the one timer that lets results landing together share a banner.
    private func scheduleResults(nowMs: Int64) {
        guard resultTask == nil, let model, model.notifyAuthorized == true,
              !model.settings.isQuiet(at: nowMs), let wait = results.dueInMs(nowMs: nowMs)
        else { return }
        resultTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(max(50, wait)))
            guard !Task.isCancelled, let self else { return }
            self.resultTask = nil
            self.postResults(nowMs: ScanEngine.nowMs())
        }
    }

    /// One banner for every result owed one, but for those whose terminal
    /// came to the front meanwhile.
    func postResults(nowMs: Int64) {
        // Asked again as they go out: quiet time may have held them a while.
        if resultsAreSilent { results.silence(results.owed) }
        guard let model, model.notifyAuthorized == true, !model.settings.isQuiet(at: nowMs) else { return }
        let byKey = Self.byRowKey(model.rows)
        var rows = results.owed.compactMap { byKey[$0] }
        let watched = rows.filter { promptInFront($0) == true }
        results.silence(watched.map(\.key))
        rows.removeAll { row in watched.contains { $0.key == row.key } }
        guard let banner = ResultBanner.make(rows, facts: { model.facts(for: $0) }, changes: { model.changes[$0] }, lang: model.lang) else { return }
        results.posted(rows.map(\.key), bannerID: banner.id)
        deliverResultBanner(banner) { [weak self] success in
            guard let self else { return }
            if success { self.bannersPosted += 1 } else { self.bannersRefused += 1 }
            // Looked at while it was on its way.
            if success, !self.results.isOpen(bannerID: banner.id) { self.withdraw([banner.id]) }
        }
    }

    /// An app came to the front. When it holds exactly one listed session,
    /// that session's result is in front of the person — the same evidence
    /// a hook's own `front` is. With several (tabs), nothing is assumed.
    ///
    /// Two seconds in the same app: the next one that comes forward starts
    /// the count again.
    func appCameForward() {
        frontCheck?.cancel()
        frontCheck = nil
        guard let model, !model.previewFixtureActive, model.rows.contains(where: \.isYourTurn) else { return }
        frontCheck = Task { @MainActor [weak self] in
            // Passing through (⌘Tab) is not looking.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.markFrontResultSeen()
        }
    }

    func markFrontResultSeen() {
        guard let model else { return }
        let front = model.rows.filter { promptInFront($0) == true }
        guard front.count == 1, let row = front.first, row.isYourTurn else { return }
        model.markTurnSeen(row)
        DebugLog.write("result seen in its terminal")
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
        let isResult = model.rows.contains { $0.key.description == rowKey && $0.isYourTurn }
        if isResult || ledger.isOpen(rowKey: rowKey) {
            model.focusAgent(idRaw: agent, session: session, rowKey: rowKey)
        } else {
            model.requestTrayReveal()
        }
    }

    /// "Looked at" on a result's banner; one naming several marks them all.
    func handleBannerSeen(bannerID: String) {
        guard let model else { return }
        let named = results.keys(bannerID: bannerID)
        for row in model.rows where named.contains(row.key) { model.markTurnSeen(row) }
    }

    func handleBannerIgnore(rowKey: String) {
        guard let model else { return }
        let target = BannerIntent.ignoreTarget(rowKey: rowKey, rows: model.rows)
        if let target { model.dismissWaiting(target) }
        DebugLog.write("banner ignore n=\(target == nil ? 0 : 1)")
    }
}
