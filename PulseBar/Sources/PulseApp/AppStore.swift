import AppKit
import Darwin
import Foundation
import Observation
import PulseKit

package enum DetailTab: String, CaseIterable, Sendable {
    case summary
    case diff
}

/// Single unidirectional `@MainActor @Observable` store for the entire Pulse application.
/// All SQLite I/O, process scanning, Git reading, transcript enrichment, and hook installation run off-main.
@MainActor
@Observable
package final class AppStore {
    // MARK: - Published UI State

    package private(set) var projection: InboxProjection = .empty
    /// What the review window shows. The popover keeps its own place, so a glance never turns the page there.
    package var selectedKey: SessionKey?
    package var popoverKey: SessionKey?
    package var selectedReviewed: ReviewedTurn?
    package var isPinned: Bool = false
    package var workbenchOpen: Bool = false
    package var workbenchPinned: Bool = false
    package var activeTab: DetailTab = .summary
    package private(set) var selectedDiff: TurnDiff?
    package var selectedDiffFile: String?
    package var quietExpanded: Bool = false
    package var reviewedExpanded: Bool = false
    package var windowHistoryExpanded: Bool = true
    /// The cursor is in the search: the popover's, and the review window's.
    package var isFiltering: Bool = false
    package var isWindowFiltering: Bool = false
    /// One search, over live sessions and history alike.
    package var filterText: String = "" {
        didSet { if filterText != oldValue { loadHistory() } }
    }
    package private(set) var historyTurns: [ReviewedTurn] = []
    /// The popover searches for itself: a word left in the review window must not hide who is waiting.
    package var popoverFilterText: String = "" {
        didSet { if popoverFilterText != oldValue { loadHistory() } }
    }
    package private(set) var popoverHistory: [ReviewedTurn] = []
    package private(set) var diffHunkNonce: Int = 0
    package private(set) var diffHunkDelta: Int = 0
    package var diffHunkTotal: Int = 0

    /// The turn `selectedDiff` belongs to (or would).
    private(set) var loadedTurn: TurnRef?
    private var loadingRecord = false
    private var readingTurns: Set<TurnRef> = []
    /// Turns Git had no answer for: not a repository, or it could not be read whole.
    private var unreadableTurns: Set<TurnRef> = []

    // Settings, Diagnostics & Feedback
    package private(set) var connections: [AgentConnection] = []
    package private(set) var cliSymlinkState: HookInstaller.CLISymlinkState = .notInstalled
    package private(set) var isInstallingHooks: Bool = false
    package private(set) var connectionTestResult: String?
    package private(set) var connectionProblem: String?
    package private(set) var settings: PulseSettings = PulseSettings()
    package private(set) var loginItemStatus: LoginItemStatus = .disabled
    package private(set) var notificationAuth: NotificationAuthState = .unknown
    package private(set) var shortcutConflict: Bool = false
    package private(set) var toastMessage: String?
    package private(set) var toastAllowsUndo: Bool = false
    package var panelOpen: Bool = false

    package var canUndo: Bool { !undoStack.isEmpty }

    // MARK: - Callbacks Wired by AppDelegate

    package var onTogglePanel: (() -> Void)?
    /// The very first time: a small ring in the menu bar is all there would be to see.
    package var onFirstLaunch: (() -> Void)?
    /// `backToApp`: the person is done here, so the app they came from is in front again.
    package var onClosePanel: ((_ backToApp: Bool) -> Void)?
    package var isWorkbenchOnScreen: (() -> Bool)?
    package var onOpenWorkbench: ((_ selectKey: SessionKey?, _ tab: DetailTab?) -> Void)?
    package var onCloseWorkbench: (() -> Void)?
    package var onOpenSettings: ((_ tab: Int?) -> Void)?

    // MARK: - Core Services

    private struct UndoEntry {
        let snapshots: [SessionRecord]
        /// The history entries the action made.
        let reviewedIDs: Set<String>
    }

    package let l10n = L10n()
    package let directory: URL
    private let ioQueue = DispatchQueue(label: "io.github.hxddh.pulse.io", qos: .userInitiated)
    private var db: SQLiteStore?
    private let wakeSocket: WakeSocketServer
    private let installer: HookInstaller
    private let terminalFocus = TerminalFocus()
    private let notifications = NotificationManager()
    private let shortcut = GlobalShortcut()

    private var book = SessionBook()
    private var lastAppliedSeq: Int64 = 0
    private var discoveredProcesses: [DiscoveredProcess] = []
    /// Finished turns already looked at, so each is measured once.
    private var settledTurns: Set<TurnRef> = []
    private var undoStack: [UndoEntry] = []
    private var pidWatchers: [Int32: DispatchSourceProcess] = [:]
    private var transcriptWatchers: [SessionKey: DispatchSourceFileSystemObject] = [:]
    private var transcriptFileURLs: [SessionKey: URL] = [:]
    private var transcriptDebounceTasks: [SessionKey: Task<Void, Never>] = [:]
    private var planner = NotificationPlanner()
    private var tickTask: Task<Void, Never>?
    private var processScanTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    /// A banner may be clicked before the sessions are read back.
    private var isLoaded = false
    private var waitingBannerAction: (NotificationManager.BannerAction, SessionKey?)?
    private var lastPruneMs: Int64 = 0
    private var scanIntervalSec = 25
    private var workspaceObservers: [NSObjectProtocol] = []
    private var displayAsleep = false

    package init(directory: URL = SQLiteStore.defaultDirectory()) {
        self.directory = directory
        self.wakeSocket = WakeSocketServer(directory: directory)
        let loaded = Self.loadSettings(from: directory)
        self.settings = loaded
        self.installer = HookInstaller(pulseDirectory: directory)
        self.isPinned = loaded.panelPinned
        self.workbenchPinned = loaded.workbenchPinned
    }

    // MARK: - Lifecycle

    package func start() {
        db = try? SQLiteStore(directory: directory)
        loginItemStatus = LoginItemManager.currentStatus()

        notifications.onAction = { [weak self] action, key in
            self?.handleNotificationAction(action, key: key)
        }
        notifications.onAuthChange = { [weak self] in self?.notificationAuth = $0 }
        notifications.configure()

        applyShortcut()

        // Seed launcher, inspect agent connections and CLI symlink off-main.
        ioQueue.async { [installer, db] in
            installer.seedLauncher()
            installer.tidyEarlierVersions()
            db?.dropRetiredTables()
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            var conns = installer.inspectAll(diagnostics: diag)
            // Hooks the person already connected keep up with this version; nothing new is connected.
            let stale = conns.filter(\.state.isOutdated)
            if !stale.isEmpty {
                for conn in stale { _ = installer.install(conn.agent) }
                conns = installer.inspectAll(diagnostics: diag)
            }
            let cliState = installer.inspectCLISymlink()
            Task { @MainActor [weak self] in
                self?.found(conns, cliState)
            }
        }

        bootstrapFromStore()

        // Sub-ms datagram wakeup from pulse-hook.
        _ = wakeSocket.start { [weak self] in
            Task { @MainActor [weak self] in
                self?.ingestNewEvents()
            }
        }

        // Observe display sleep / wake to park timers cleanly.
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.displayAsleep = true }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.displayAsleep = false
                self?.refreshAll()
            }
        }
        workspaceObservers = [sleepObs, wakeObs]

        startBackgroundLoops()
    }

    package func stop() {
        tickTask?.cancel()
        processScanTask?.cancel()
        watchdogTask?.cancel()
        for source in pidWatchers.values { source.cancel() }
        pidWatchers.removeAll()
        for source in transcriptWatchers.values { source.cancel() }
        transcriptWatchers.removeAll()
        for task in transcriptDebounceTasks.values { task.cancel() }
        transcriptDebounceTasks.removeAll()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        wakeSocket.stop()
        shortcut.unregister()
        // What was just written comes first; then the final snapshot.
        ioQueue.sync {}
        let sessions = book.allSessions
        let callers = book.serializedSubagentCallers
        let seq = lastAppliedSeq
        if let db {
            try? db.saveSnapshot(sessions: sessions, lastSeq: seq, subagentCallers: callers)
        }
    }

    package func refreshAll() {
        ingestNewEvents()
        scanProcesses()
        refreshConnections()
        notifications.refreshAuthorization()
        loginItemStatus = LoginItemManager.currentStatus()
    }

    // MARK: - Selection, Filtering & Grouping Helpers

    package var selectedItem: InboxItem? {
        guard selectedReviewed == nil else { return nil }
        if let selectedKey, let match = projection.items.first(where: { $0.record.key == selectedKey }) {
            return match
        }
        return projection.items.first
    }

    /// Where the session on screen works.
    package var selectedFolder: String { selectedReviewed?.cwd ?? selectedItem?.record.cwd ?? "" }

    package var popoverItem: InboxItem? {
        let items = popoverItems
        return items.first { $0.record.key == popoverKey } ?? items.first
    }

    private static func query(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    package var isSearching: Bool { !Self.query(filterText).isEmpty }
    package var isPopoverSearching: Bool { !Self.query(popoverFilterText).isEmpty }

    /// The sessions listed first: every match of a search, else those that are busy, waiting or done.
    package var mainItems: [InboxItem] { items(matching: filterText) }
    package var popoverMainItems: [InboxItem] { items(matching: popoverFilterText) }

    private func items(matching text: String) -> [InboxItem] {
        let needle = Self.query(text).lowercased()
        guard !needle.isEmpty else {
            let active = projection.activeItems
            return active.isEmpty ? projection.items : active
        }
        return projection.items.filter { item in
            let record = item.record
            return [record.displayTitle, record.projectName, record.branch, record.agent.displayName,
                    record.agent.rawValue, record.currentPrompt]
                .contains { $0?.lowercased().contains(needle) == true }
        }
    }

    /// The quiet ones under their own fold; none when the list has them already.
    package var foldedQuietItems: [InboxItem] { quietItems(apartFrom: isSearching) }
    package var popoverQuietItems: [InboxItem] { quietItems(apartFrom: isPopoverSearching) }

    private func quietItems(apartFrom searching: Bool) -> [InboxItem] {
        searching || projection.activeItems.isEmpty ? [] : projection.quietItems
    }

    package var visibleItems: [InboxItem] { mainItems + (quietExpanded ? foldedQuietItems : []) }
    package var popoverItems: [InboxItem] { popoverMainItems + (quietExpanded ? popoverQuietItems : []) }

    /// One row of the review window's list.
    package enum ListEntry: Hashable, Sendable {
        case live(SessionKey)
        case reviewed(String)
    }

    package var selectedEntry: ListEntry? {
        if let selectedReviewed { return .reviewed(selectedReviewed.id) }
        return (selectedItem?.record.key).map(ListEntry.live)
    }

    package func select(_ entry: ListEntry) {
        switch entry {
        case .live(let key): select(key)
        case .reviewed(let id): if let turn = historyTurns.first(where: { $0.id == id }) { selectReviewed(turn) }
        }
    }

    /// The rows in the order they are drawn, for the arrow keys.
    private var windowEntries: [ListEntry] {
        let main = settings.groupByProject ? projectGroups.flatMap(\.items) : mainItems
        let live = main + (quietExpanded ? foldedQuietItems : [])
        let history = windowHistoryExpanded || isSearching ? historyTurns : []
        return live.map { .live($0.record.key) } + history.map { .reviewed($0.id) }
    }

    package struct ProjectGroup: Identifiable, Sendable {
        package let id: String
        package let name: String
        package let items: [InboxItem]
    }

    package var projectGroups: [ProjectGroup] {
        var order: [String] = []
        var map: [String: [InboxItem]] = [:]
        for item in mainItems {
            let groupName = item.record.projectName ?? (l10n.isZh ? "其他会话" : "Other Sessions")
            if map[groupName] == nil {
                order.append(groupName)
            }
            map[groupName, default: []].append(item)
        }
        return order.map { name in
            ProjectGroup(id: name, name: name, items: map[name] ?? [])
        }
    }

    package func select(_ key: SessionKey?, tab: DetailTab? = nil) {
        selectedReviewed = nil
        selectedKey = key
        if let tab { activeTab = tab }
        syncSelectedDiff()
    }

    package func selectReviewed(_ turn: ReviewedTurn) {
        selectedReviewed = turn
        selectedKey = nil
        syncSelectedDiff()
    }

    package func openInWorkbench(key: SessionKey? = nil, tab: DetailTab? = nil) {
        if let key {
            select(key, tab: tab)
        } else if let tab {
            activeTab = tab
        }
        if !isPinned { onClosePanel?(false) }
        onOpenWorkbench?(key ?? selectedKey, tab)
    }

    package func openReviewedInWorkbench(_ turn: ReviewedTurn) {
        selectReviewed(turn)
        if !isPinned { onClosePanel?(false) }
        onOpenWorkbench?(nil, .summary)
    }

    package func setActiveTab(_ tab: DetailTab) {
        activeTab = tab
    }

    package func clearFilter() {
        filterText = ""
        isWindowFiltering = false
    }

    package func clearPopoverFilter() {
        popoverFilterText = ""
        isFiltering = false
    }

    package func togglePinned() {
        isPinned.toggle()
        updateSetting { $0.panelPinned = isPinned }
    }

    package func toggleWorkbenchPinned() {
        workbenchPinned.toggle()
        updateSetting { $0.workbenchPinned = workbenchPinned }
    }

    package func jumpDiffHunk(delta: Int) {
        diffHunkDelta = delta
        diffHunkNonce &+= 1
    }

    /// History, or what the search finds in it.
    private func loadHistory() {
        changeHistory { _ in }
    }

    // MARK: - What a Turn Changed

    /// One finished turn: its session, and when it ended.
    package struct TurnRef: Hashable, Sendable {
        package let key: SessionKey
        package let endedAtMs: Int64
    }

    /// What the Changes tab can say about the selection.
    package enum ChangesState: Equatable {
        case measured(TurnDiff)
        case reading
        /// No turn has ended here yet, or none is waiting for review.
        case noFinishedTurn(working: Bool)
        /// Nobody measured it as it ended. `canReadNow`: reading now may count work done since.
        case notMeasured(canReadNow: Bool)
        /// Pulse never saw it start, so it cannot tell which changes are its own.
        case startUnknown
        case unreadable
        /// It was measured, but the text of so old a change is no longer kept.
        case textNotKept
    }

    package var changesState: ChangesState {
        guard let turn = selectedTurn else {
            return .noFinishedTurn(working: selectedItem.map { $0.record.status.isWorking || $0.record.status.isWaiting } ?? false)
        }
        if let selectedDiff, loadedTurn == turn { return .measured(selectedDiff) }
        if readingTurns.contains(turn) || loadingRecord { return .reading }
        if unreadableTurns.contains(turn) { return .unreadable }
        if (selectedReviewed?.outcome ?? selectedItem?.record.status.outcome)?.diffSummary != nil { return .textNotKept }
        if selectedReviewed != nil { return .notMeasured(canReadNow: false) }
        guard let item = selectedItem, case .ready(let outcome) = item.record.status else { return .notMeasured(canReadNow: false) }
        return outcome.startedAtMs == nil ? .startUnknown : .notMeasured(canReadNow: true)
    }

    /// The diff was read long after the turn ended, so it may hold later work.
    package var selectedDiffIsLate: Bool {
        guard let selectedDiff, let loadedTurn else { return false }
        return selectedDiff.capturedAtMs - loadedTurn.endedAtMs > Self.promptMeasureMs
    }

    private static let promptMeasureMs: Int64 = 60_000

    private var selectedTurn: TurnRef? {
        if let turn = selectedReviewed { return TurnRef(key: turn.key, endedAtMs: turn.outcome.endedAtMs) }
        guard let item = selectedItem, case .ready(let outcome) = item.record.status else { return nil }
        return TurnRef(key: item.record.key, endedAtMs: outcome.endedAtMs)
    }

    /// For a result nobody measured as it ended.
    package func readChangesNow() {
        guard changesState == .notMeasured(canReadNow: true), let turn = selectedTurn else { return }
        measure(turn, late: true)
    }

    private func measure(_ turn: TurnRef, late: Bool) {
        let others = book.workStretches
        guard let stretch = others.first(where: { $0.key == turn.key && $0.endMs == turn.endedAtMs }),
              readingTurns.insert(turn).inserted
        else { return }
        Task {
            let measured = await GitDiffEngine.measureTurn(stretch, others: others)
            readingTurns.remove(turn)
            guard var diff = measured else {
                unreadableTurns.insert(turn)
                return
            }
            if late { diff.capturedAtMs = nowMs() }
            let kept = diff
            let reviewed = book.attachDiffSummary(
                diff.summary, branch: diff.branch, forKey: turn.key, endedAtMs: turn.endedAtMs
            )
            if let reviewed { saveReviewed([reviewed]) }
            if let db {
                ioQueue.async { try? db.saveDiff(kept, forKey: turn.key, endedAtMs: turn.endedAtMs) }
            }
            if loadedTurn == turn { selectedDiff = diff }
            reproject(nowMs: nowMs())
            saveSnapshotAsync()
        }
    }

    /// Looks at each finished turn once: what it changed, and what its transcript adds.
    private func settleFinishedTurns(nowMs: Int64) {
        for session in book.allSessions {
            guard case .ready(let outcome) = session.status else { continue }
            let settledKey = TurnRef(key: session.originKey, endedAtMs: outcome.endedAtMs)
            guard settledTurns.insert(settledKey).inserted else { continue }
            // Git is read as the turn ends or not at all: later, the folder may hold someone else's work.
            guard nowMs - outcome.endedAtMs <= Self.promptMeasureMs else { continue }
            let turn = TurnRef(key: session.key, endedAtMs: outcome.endedAtMs)
            if outcome.diffSummary == nil { measure(turn, late: false) }
            enrich(turn, agent: session.agent, sessionID: session.originSessionID, cwd: session.cwd)
        }
    }

    private func enrich(_ turn: TurnRef, agent: AgentID, sessionID: String, cwd: String) {
        guard settings.transcriptEnrichment, agent == .claude || agent == .codex else { return }
        Task {
            let found = await Task.detached(priority: .utility) {
                TranscriptEnricher.enrich(agent: agent, sessionID: sessionID, cwd: cwd)
            }.value
            guard let found, case .ready(let outcome) = book.sessions[turn.key]?.status,
                  outcome.endedAtMs == turn.endedAtMs
            else { return }
            book.applyEnrichment(
                title: found.title, lastWords: found.lastWords, failedError: found.failedError,
                forKey: turn.key, nowMs: nowMs()
            )
            reproject(nowMs: nowMs())
        }
    }

    /// Keeps `selectedDiff` that of the turn on screen, whatever changed the selection or the turn.
    private func syncSelectedDiff() {
        let turn = selectedTurn
        guard turn != loadedTurn else { return }
        loadedTurn = turn
        selectedDiff = nil
        selectedDiffFile = nil
        diffHunkTotal = 0
        loadingRecord = false
        guard let turn, let db else { return }
        let fallbackKey = selectedReviewed == nil ? selectedItem?.record.setAsideFrom : nil
        loadingRecord = true
        ioQueue.async {
            let loaded = (try? db.loadDiff(forKey: turn.key, endedAtMs: turn.endedAtMs))
                ?? fallbackKey.flatMap { try? db.loadDiff(forKey: $0, endedAtMs: turn.endedAtMs) }
            Task { @MainActor [weak self] in
                guard let self, self.loadedTurn == turn else { return }
                self.loadingRecord = false
                if self.selectedDiff == nil { self.selectedDiff = loaded }
            }
        }
    }

    // MARK: - Core User Actions

    package func jumpToSession(_ item: InboxItem) {
        let key = item.record.key
        let plan = item.landingPlan
        let isReady = item.record.status.isReady

        Task {
            let outcome = await terminalFocus.land(plan: plan)
            switch outcome {
            case .busy:
                return
            case .copiedAttach:
                showToast(l10n.copiedAttachToast)
            case .exact, .window:
                if isReady { markSeen(key) }
                if !isPinned { onClosePanel?(false) }
            case .appOnly(let triedAutomation):
                // The right app, perhaps not the right tab: the result is not taken as seen.
                showToast(l10n.openedAppOnly(needsPermission: triedAutomation || !TerminalFocus.isAccessibilityTrusted()),
                          untilSeen: true)
                if !isPinned { onClosePanel?(false) }
            case .failed:
                showToast(l10n.terminalNotFound, untilSeen: true)
                scanProcesses()
            }
        }
    }

    package func dismissOrMarkSeen(_ key: SessionKey) {
        guard let item = projection.items.first(where: { $0.record.key == key }) else { return }
        let kind: EventKind
        let eventName: String
        let toastText: String
        if item.record.status.isWaiting {
            kind = .dismiss
            eventName = "pulse.dismiss"
            toastText = l10n.dismissedToast
        } else if item.record.status.isReady {
            kind = .seen
            eventName = "pulse.seen"
            toastText = l10n.markedSeenToast
        } else {
            return
        }

        let before = book.sessions[key]
        let now = nowMs()
        let ev = PulseEvent(
            tsMs: now,
            agent: item.record.agent,
            kind: kind,
            eventName: eventName,
            sessionID: item.record.sessionID,
            cwd: item.record.cwd
        )
        let reviewed = updateBook { $0.apply(ev) }
        if let before { pushUndo(UndoEntry(snapshots: [before], reviewedIDs: Set(reviewed.map(\.id)))) }
        persistLocalEvent(ev)
        advanceSelectionAfterAction(actedOn: key)
        reproject(nowMs: now)
        saveSnapshotAsync()
        showToast(toastText, allowUndo: true)
    }

    package func markSeen(_ key: SessionKey) {
        guard let item = projection.items.first(where: { $0.record.key == key }),
              item.record.status.isReady
        else { return }
        dismissOrMarkSeen(key)
    }

    package func markAllSeen() {
        let readyItems = projection.items.filter { $0.record.status.isReady }
        guard !readyItems.isEmpty else { return }

        let snapshots = readyItems.compactMap { book.sessions[$0.record.key] }
        let now = nowMs()
        var reviewedIDs: Set<String> = []
        for item in readyItems {
            let ev = PulseEvent(
                tsMs: now,
                agent: item.record.agent,
                kind: .seen,
                eventName: "pulse.seen",
                sessionID: item.record.sessionID,
                cwd: item.record.cwd
            )
            reviewedIDs.formUnion(updateBook { $0.apply(ev) }.map(\.id))
            persistLocalEvent(ev)
        }
        if !snapshots.isEmpty { pushUndo(UndoEntry(snapshots: snapshots, reviewedIDs: reviewedIDs)) }
        reproject(nowMs: now)
        saveSnapshotAsync()
        showToast(l10n.markedSeenToast, allowUndo: true)
    }

    /// A session only seen as a running process is not Pulse's to put away: it would be back at the next look.
    package func canArchive(_ key: SessionKey) -> Bool { book.sessions[key] != nil }

    package func archiveSession(_ key: SessionKey) {
        guard let item = projection.items.first(where: { $0.record.key == key }), let before = book.sessions[key] else { return }
        let now = nowMs()
        let ev = PulseEvent(
            tsMs: now,
            agent: item.record.agent,
            kind: .archive,
            eventName: "pulse.archive",
            sessionID: item.record.sessionID,
            cwd: item.record.cwd
        )
        let reviewed = updateBook { $0.apply(ev) }
        pushUndo(UndoEntry(snapshots: [before], reviewedIDs: Set(reviewed.map(\.id))))
        persistLocalEvent(ev)
        advanceSelectionAfterAction(actedOn: key)
        reproject(nowMs: now)
        saveSnapshotAsync()
        showToast(l10n.isZh ? "已收起" : "Put away", allowUndo: true)
    }

    package func undoLastAction() {
        guard let entry = undoStack.popLast() else { return }
        // A session that has moved on keeps its new state; its old result stays in history.
        let restored = entry.snapshots.filter { snap in
            guard let current = book.sessions[snap.key]?.status else { return true }
            return current.isIdle || (current.isWaiting && snap.status.isWaiting)
        }
        guard !restored.isEmpty else {
            showToast(l10n.sessionMovedOnToast)
            return
        }
        let restoredKeys = Set(restored.map(\.key))
        let ids = Set(book.reviewedHistory.filter { entry.reviewedIDs.contains($0.id) && restoredKeys.contains($0.key) }.map(\.id))
        book.restoreSessions(restored, removingReviewedIDs: ids)
        let now = nowMs()
        for snap in restored {
            let ev = PulseEvent(
                tsMs: now,
                agent: snap.agent,
                kind: .restore,
                eventName: "pulse.restore",
                sessionID: snap.sessionID,
                cwd: snap.cwd
            )
            persistLocalEvent(ev)
        }
        deleteReviewed(ids)
        if let first = restored.first {
            selectedReviewed = nil
            selectedKey = first.key
        }
        reproject(nowMs: now)
        saveSnapshotAdvancingLocalEventsAsync()
        showToast(l10n.undoneToast, allowUndo: false)
    }

    package func restoreReviewedTurn(_ turn: ReviewedTurn) {
        guard book.restoreReviewedTurn(turn) else {
            showToast(l10n.sessionMovedOnToast)
            return
        }
        let now = nowMs()
        let ev = PulseEvent(
            tsMs: now,
            agent: turn.agent,
            kind: .restore,
            eventName: "pulse.restore",
            sessionID: turn.key.scope == .session ? turn.key.identifier : "",
            cwd: turn.cwd
        )
        persistLocalEvent(ev)
        deleteReviewed([turn.id])
        selectedReviewed = nil
        selectedKey = turn.key
        reproject(nowMs: now)
        saveSnapshotAdvancingLocalEventsAsync()
        showToast(l10n.undoneToast, allowUndo: false)
    }

    package func openDiffFileInEditor(_ relativePath: String, line: Int? = nil) {
        guard let diff = selectedDiff else { return }
        let rootURL = URL(fileURLWithPath: diff.repoRoot, isDirectory: true).standardizedFileURL
        let fileURL = rootURL.appendingPathComponent(relativePath).standardizedFileURL
        guard fileURL.path.hasPrefix(rootURL.path + "/") else { return }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            showToast(l10n.fileGoneToast)
            return
        }
        let hostBundle = selectedItem?.record.landing.hostBundleID
        let prefBundle = settings.preferredEditorBundle
        Task {
            let opened = await terminalFocus.openFileInRunningEditor(
                filePath: fileURL.path,
                line: line,
                preferredHostBundle: hostBundle,
                settingsPreferredBundle: prefBundle
            )
            if !opened { showToast(l10n.noRunningEditorToast) }
        }
    }

    package func installCLISymlink() {
        ioQueue.async { [installer] in
            _ = installer.installCLISymlink()
            let state = installer.inspectCLISymlink()
            Task { @MainActor [weak self] in
                self?.cliSymlinkState = state
            }
        }
    }

    package func removeCLISymlink() {
        ioQueue.async { [installer] in
            _ = installer.removeCLISymlink()
            let state = installer.inspectCLISymlink()
            Task { @MainActor [weak self] in
                self?.cliSymlinkState = state
            }
        }
    }

    package func copyText(inWorkbench: Bool = true) {
        if inWorkbench, let reviewed = selectedReviewed {
            let text: String
            if activeTab == .diff, let diff = selectedDiff, !diff.unifiedPatch.isEmpty {
                text = diff.unifiedPatch
            } else {
                text = reviewed.outcome.summary.isEmpty ? reviewed.title : reviewed.outcome.summary
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            showToast(l10n.copiedToast)
            return
        }
        guard let item = inWorkbench ? selectedItem : popoverItem else { return }
        let text: String
        switch item.record.status {
        case .waiting(let w):
            text = w.prompt.isEmpty ? l10n.waitLabel(w.kind) : w.prompt
        case .ready(let o):
            if inWorkbench, activeTab == .diff, let diff = selectedDiff, !diff.unifiedPatch.isEmpty {
                text = diff.unifiedPatch
            } else {
                text = o.summary.isEmpty ? item.record.displayTitle : o.summary
            }
        default:
            text = item.record.lastWords.isEmpty ? item.record.displayTitle : item.record.lastWords
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(l10n.copiedToast)
    }

    private func pushUndo(_ entry: UndoEntry) {
        undoStack.append(entry)
        if undoStack.count > 15 {
            undoStack.removeFirst(undoStack.count - 15)
        }
    }

    // MARK: - Keyboard (each window its own)

    package func handleKeyDown(_ event: NSEvent, inWorkbench: Bool) -> Bool {
        // Arrows carry .function and .numericPad, and Caps Lock its own flag: only these four mean a shortcut.
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let text = event.window?.firstResponder as? NSTextView
        // An input method has the keyboard until its word is chosen.
        if text?.hasMarkedText() == true { return false }
        let editing = text?.isEditable == true
        let item = inWorkbench ? selectedItem : popoverItem

        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() ?? "" {
            case "w":
                if inWorkbench { onCloseWorkbench?() } else { onClosePanel?(true) }
            case ",":
                if !inWorkbench { onClosePanel?(false) }
                onOpenSettings?(nil)
            case "z":
                guard !editing, canUndo else { return false }
                undoLastAction()
            case "p":
                if inWorkbench { toggleWorkbenchPinned() } else { togglePinned() }
            case "r":
                refreshAll()
            case "f":
                // In the code tab, ⌘F opens the native Diff find bar instead of jumping to sidebar search.
                if text?.usesFindBar == true { return false }
                if inWorkbench && activeTab == .diff,
                   let root = event.window?.contentView,
                   let diffTextView = Self.findBarTextView(in: root)
                {
                    event.window?.makeFirstResponder(diffTextView)
                    let item = NSMenuItem()
                    item.tag = NSTextFinder.Action.showFindInterface.rawValue
                    diffTextView.performFindPanelAction(item)
                    return true
                }
                if inWorkbench { isWindowFiltering = true } else { isFiltering = true }
            case "d":
                if let item, !inWorkbench || selectedReviewed == nil { dismissOrMarkSeen(item.record.key) }
            case "y":
                openInWorkbench(key: item?.record.key, tab: .diff)
            case "c":
                // Text the person selected goes first, whatever view holds it.
                let before = NSPasteboard.general.changeCount
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                if NSPasteboard.general.changeCount == before { copyText(inWorkbench: inWorkbench) }
            default:
                return false
            }
            return true
        }
        guard flags.isEmpty else { return false }

        switch event.keyCode {
        case 53: // Esc
            if inWorkbench ? isWindowFiltering || !filterText.isEmpty : isFiltering || !popoverFilterText.isEmpty {
                if inWorkbench { clearFilter() } else { clearPopoverFilter() }
                event.window?.makeFirstResponder(nil)
                return true
            }
            guard !inWorkbench else { return false }
            onClosePanel?(true)
            return true
        case 125, 126: // Down, up
            // The list of files and the code have the arrows while they have the keyboard.
            if inWorkbench, text?.usesFindBar == true { return false }
            if inWorkbench, let list = event.window?.firstResponder as? NSTableView, list.effectiveStyle != .sourceList { return false }
            moveSelection(delta: event.keyCode == 125 ? 1 : -1, inWorkbench: inWorkbench)
            return true
        case 36, 76: // Return: to the terminal
            // In a search field of the review window it belongs to the search.
            if inWorkbench && editing { return false }
            guard let item, !inWorkbench || selectedReviewed == nil else { return false }
            jumpToSession(item)
            return true
        case 49 where !editing && !inWorkbench: // Space: read it
            openInWorkbench(key: item?.record.key)
            return true
        default:
            break
        }
        guard !editing else { return false }
        // Chinese input types its own marks on the same keys.
        switch event.characters {
        case "/", "、":
            if inWorkbench { isWindowFiltering = true } else { isFiltering = true }
        case "]", "】", "」":
            guard inWorkbench, activeTab == .diff else { return false }
            jumpDiffHunk(delta: 1)
        case "[", "【", "「":
            guard inWorkbench, activeTab == .diff else { return false }
            jumpDiffHunk(delta: -1)
        default:
            return false
        }
        return true
    }

    // MARK: - Settings & Hook Management

    package func updateSetting(_ mutate: (inout PulseSettings) -> Void) {
        let previous = settings
        var next = settings
        mutate(&next)
        guard next != previous else { return }
        settings = next
        Self.saveSettings(next, to: directory)

        // Only re-register hotkey if shortcut settings actually changed.
        if next.shortcutEnabled != previous.shortcutEnabled
            || next.shortcut != previous.shortcut
            || next.customShortcut != previous.customShortcut
        {
            applyShortcut()
        }
    }

    package func dismissSetupBanner() {
        updateSetting { $0.dismissedSetup = true }
    }

    package func setLaunchAtLogin(_ enabled: Bool) {
        loginItemStatus = LoginItemManager.setEnabled(enabled)
    }

    package func muteNotifications(minutes: Int) {
        let until = nowMs() + Int64(minutes) * 60 * 1000
        updateSetting { $0.quietUntilMs = until }
    }

    package func unmuteNotifications() {
        updateSetting { $0.quietUntilMs = 0 }
        reproject(nowMs: nowMs())
    }

    package func requestNotificationPermission() {
        notifications.requestAuthorization()
    }

    package func toggleAgentConnection(_ agent: AgentID, install: Bool) {
        guard !isInstallingHooks else { return }
        isInstallingHooks = true
        ioQueue.async { [installer, db, l10n] in
            var errors: [AgentID: Error] = [:]
            if case .failure(let error) = install ? installer.install(agent) : installer.uninstall(agent) { errors[agent] = error }
            let failures = errors.mapValues { l10n.reason($0) }
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections = conns
                self.isInstallingHooks = false
                self.report(failures)
                if install && self.notificationAuth == .notDetermined {
                    self.requestNotificationPermission()
                }
            }
        }
    }

    package func connectAllPresent() {
        guard !isInstallingHooks else { return }
        isInstallingHooks = true
        ioQueue.async { [installer, db, l10n] in
            let failures = installer.installAllPresent().mapValues { l10n.reason($0) }
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections = conns
                self.isInstallingHooks = false
                self.report(failures)
                self.updateSetting { $0.dismissedSetup = false }
                if self.notificationAuth == .notDetermined {
                    self.requestNotificationPermission()
                }
            }
        }
    }

    package func disconnectAll() {
        guard !isInstallingHooks else { return }
        isInstallingHooks = true
        ioQueue.async { [installer, db, l10n] in
            let failures = installer.uninstallAll().mapValues { l10n.reason($0) }
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections = conns
                self.isInstallingHooks = false
                self.report(failures)
                self.updateSetting { $0.dismissedSetup = true }
            }
        }
    }

    package func runConnectionTest() {
        let launcher = installer.launcherURL
        let dir = directory
        Task {
            guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
                connectionTestResult = l10n.isZh ? "还没有连接任何 Agent" : "No agent is connected yet"
                return
            }
            // The launcher always exits 0: only a mark made by this very run says the message arrived.
            let pingFile = dir.appendingPathComponent("hook-ping")
            try? FileManager.default.removeItem(at: pingFile)
            let out = await AsyncProcess.run(executableURL: launcher, arguments: ["--ping"], timeoutSeconds: 3.0)
            if out.status == 0 && FileManager.default.fileExists(atPath: pingFile.path) {
                connectionTestResult = l10n.isZh ? "正常，Pulse 收得到消息" : "Working: Pulse gets their messages"
            } else {
                connectionTestResult = l10n.isZh ? "收不到消息，请把 Pulse 放进「应用程序」文件夹再试" : "No message arrived. Move Pulse to Applications and try again"
            }
        }
    }

    package func copyDiagnosticsReport() {
        let connectionsSnapshot = connections
        let itemsSnapshot = projection.items
        let trusted = TerminalFocus.isAccessibilityTrusted()
        ioQueue.async { [db, weak self] in
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            var lines: [String] = [
                "Pulse \(PulseVersion.displayVersion) (\(PulseVersion.distributionChannel), \(PulseVersion.gitCommit))",
                "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                "Events stored: \(diag.eventCount), lastSeq: \(diag.lastSeq), dbBytes: \(diag.databaseBytes)",
                "Accessibility trusted: \(trusted)",
                "Agents:",
            ]
            for conn in connectionsSnapshot where conn.presentOnMac || conn.state != .notInstalled {
                lines.append("  - \(conn.agent.rawValue): \(conn.state)\(conn.caveat.map { " (\($0))" } ?? "")")
            }
            lines.append("Sessions (\(itemsSnapshot.count)):")
            for item in itemsSnapshot {
                lines.append("  - \(item.record.agent.rawValue) [\(item.record.key.shortDigest)] prio=\(item.record.status.priority) landing=\(item.landingPlan.precision.rawValue)")
            }
            let report = lines.joined(separator: "\n")
            Task { @MainActor [weak self] in
                guard let self else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                self.showToast(self.l10n.copiedToast)
            }
        }
    }

    // MARK: - Private Pipeline

    private func bootstrapFromStore() {
        guard let db else { return }
        ioQueue.async { [weak self] in
            let (sessions, lastSeq, callers) = (try? db.loadFullSnapshot()) ?? ([], 0, [:])
            let tail = (try? db.readAllEvents(afterSeq: lastSeq)) ?? []
            let history = (try? db.searchReviewedTurns(query: "", limit: 150)) ?? []
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.book.load(sessions, subagentCallers: callers, reviewedHistory: history)
                self.historyTurns = history
                self.popoverHistory = history
                self.lastAppliedSeq = lastSeq
                let now = self.nowMs()
                self.updateBook { book in
                    for ev in tail { book.apply(ev) }
                    _ = book.tick(nowMs: now)
                }
                self.lastAppliedSeq = max(self.lastAppliedSeq, tail.last?.seq ?? 0)
                self.isLoaded = true
                self.tellOfRecovery()
                self.reproject(nowMs: now)
                self.scanProcesses()
                if let (action, key) = self.waitingBannerAction {
                    self.waitingBannerAction = nil
                    self.handleNotificationAction(action, key: key)
                }
            }
        }
    }

    private func ingestNewEvents() {
        guard let db else { return }
        let after = lastAppliedSeq
        ioQueue.async { [weak self] in
            guard let events = try? db.readAllEvents(afterSeq: after), !events.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let fresh = events.filter { $0.seq > self.lastAppliedSeq }
                guard let last = fresh.last else { return }
                let running = self.runningTurns
                let now = self.nowMs()
                self.updateBook { book in
                    // Pulse's own events were applied as the person acted; the log keeps them for a restart.
                    for ev in fresh where !ev.eventName.hasPrefix("pulse.") { book.apply(ev) }
                    _ = book.tick(nowMs: now)
                }
                self.lastAppliedSeq = last.seq
                self.reproject(nowMs: now)
                self.saveSnapshotAsync()
                for (key, startedAtMs) in self.runningTurns where running[key] != startedAtMs {
                    self.lookAtStart(of: key, startedAtMs: startedAtMs)
                }
            }
        }
    }

    /// The log was damaged and started over, here or by a hook: the person hears of it once.
    private func tellOfRecovery() {
        guard let db else { return }
        ioQueue.async { [weak self] in
            guard let damaged = db.recoveredFrom else { return }
            let name = damaged.lastPathComponent
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.showToast(self.l10n.recoveredData(name), untilSeen: true) {
                    self.ioQueue.async { db.acknowledgeRecovery() }
                }
            }
        }
    }

    private var runningTurns: [SessionKey: Int64] {
        Dictionary(uniqueKeysWithValues: book.allSessions.compactMap { session in
            guard session.status.isWorking, let startedAtMs = session.turnStartMs else { return nil }
            return (session.key, startedAtMs)
        })
    }

    /// As a turn begins: its branch, and what was already changed in its folder, which is not its work.
    private func lookAtStart(of key: SessionKey, startedAtMs: Int64) {
        guard let cwd = book.sessions[key]?.cwd, !cwd.isEmpty else { return }
        Task {
            async let branch = Task.detached { GitDiffEngine.quickBranch(cwd: cwd) }.value
            if let state = await GitDiffEngine.dirtyState(cwd: cwd) {
                book.attachStart(state, forKey: key, startedAtMs: startedAtMs)
            }
            if let branch = await branch { book.setBranch(branch, forKey: key) }
            reproject(nowMs: nowMs())
        }
    }

    /// Every change to the book goes through here: turns it moves to history are saved, whoever moved them.
    @discardableResult
    private func updateBook(_ change: (inout SessionBook) -> Void) -> [ReviewedTurn] {
        let known = Set(book.reviewedHistory.map(\.id))
        change(&book)
        let new = book.reviewedHistory.filter { !known.contains($0.id) }
        if !new.isEmpty { saveReviewed(new) }
        return new
    }

    private func scanProcesses() {
        let trackedPIDs = book.allSessions.compactMap { s -> (Int32, AgentID, Int64?)? in
            s.pid > 1 && !s.closed ? (s.pid, s.agent, s.pidStartMs) : nil
        }
        ioQueue.async { [weak self] in
            let live = ProcessMonitor.scanAgents()
            var deadPIDs: [Int32] = []
            for (pid, agent, startMs) in trackedPIDs {
                if !ProcessMonitor.isStillRunning(pid: pid, agent: agent, expectedStartMs: startMs) {
                    deadPIDs.append(pid)
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if Set(live.map(\.pid)) != Set(self.discoveredProcesses.map(\.pid)) { self.scanIntervalSec = 25 }
                self.discoveredProcesses = live
                let now = self.nowMs()
                self.updateBook { book in
                    for pid in deadPIDs { book.markProcessExited(pid: pid) }
                    _ = book.tick(nowMs: now)
                }
                self.reproject(nowMs: now)
            }
        }
    }

    private func syncProcessWatchers() {
        var livePIDs: Set<Int32> = []
        for s in book.allSessions where s.pid > 1 && !s.closed {
            livePIDs.insert(s.pid)
        }
        for proc in discoveredProcesses where proc.pid > 1 {
            livePIDs.insert(proc.pid)
        }

        for (pid, source) in pidWatchers where !livePIDs.contains(pid) {
            source.cancel()
            pidWatchers.removeValue(forKey: pid)
        }

        for pid in livePIDs where pidWatchers[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: ioQueue)
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleInstantProcessExit(pid: pid)
                }
            }
            pidWatchers[pid] = source
            source.resume()
        }
    }

    private func handleInstantProcessExit(pid: Int32) {
        if let source = pidWatchers.removeValue(forKey: pid) {
            source.cancel()
        }
        discoveredProcesses.removeAll { $0.pid == pid }
        // Async Stop / SessionEnd hooks often finish writing 50-300ms after the parent agent exits:
        // give them a brief grace window before marking the session exited so results & diffs aren't lost.
        ingestNewEvents()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self else { return }
            self.ingestNewEvents()
            self.ioQueue.async { [weak self] in
                Task { @MainActor [weak self] in self?.finishProcessExit(pid: pid) }
            }
        }
    }

    private func finishProcessExit(pid: Int32) {
        let now = nowMs()
        updateBook { book in
            book.markProcessExited(pid: pid)
            _ = book.tick(nowMs: now)
        }
        reproject(nowMs: now)
        saveSnapshotAsync()
    }

    private func runActiveWatchdogPass() {
        guard settings.transcriptEnrichment else {
            for source in transcriptWatchers.values { source.cancel() }
            transcriptWatchers.removeAll()
            transcriptFileURLs.removeAll()
            for task in transcriptDebounceTasks.values { task.cancel() }
            transcriptDebounceTasks.removeAll()
            return
        }
        let now = nowMs()
        var activeWorkingKeys: Set<SessionKey> = []
        var candidates: [(SessionKey, AgentID, String, String)] = []

        for s in book.allSessions where s.status.isWorking && !s.closed && !s.sessionID.isEmpty {
            guard s.agent == .codex || s.agent == .claude else { continue }
            activeWorkingKeys.insert(s.key)
            let thresholdMs: Int64 = (s.agent == .codex) ? 25_000 : 45_000
            if now - s.lastEventMs >= thresholdMs {
                candidates.append((s.key, s.agent, s.sessionID, s.cwd))
            }
        }

        for key in Array(transcriptWatchers.keys) where !activeWorkingKeys.contains(key) {
            releaseTranscriptWatcher(for: key)
        }

        for (key, agent, sessionID, cwd) in candidates {
            probeSingleWorkingSession(key: key, agent: agent, sessionID: sessionID, cwd: cwd)
        }
    }

    private func releaseTranscriptWatcher(for key: SessionKey) {
        if let source = transcriptWatchers.removeValue(forKey: key) {
            source.cancel()
        }
        transcriptFileURLs.removeValue(forKey: key)
        if let task = transcriptDebounceTasks.removeValue(forKey: key) {
            task.cancel()
        }
    }

    private func probeSingleWorkingSession(key: SessionKey, agent: AgentID, sessionID: String, cwd: String) {
        let cachedURL = transcriptFileURLs[key]
        ioQueue.async { [weak self] in
            guard let probe = TranscriptEnricher.probeActiveRun(
                agent: agent,
                sessionID: sessionID,
                cwd: cwd,
                knownFileURL: cachedURL
            ) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let current = self.book.sessions[key], current.status.isWorking else {
                    self.releaseTranscriptWatcher(for: key)
                    return
                }

                self.transcriptFileURLs[key] = probe.fileURL
                self.attachTranscriptWatcherIfNeeded(key: key, agent: agent, sessionID: sessionID, cwd: cwd, fileURL: probe.fileURL)

                let now = self.nowMs()
                if let stopped = probe.stoppedAtMs, self.book.applyStop(at: stopped, forKey: key) {
                    self.releaseTranscriptWatcher(for: key)
                    self.reproject(nowMs: now)
                    self.saveSnapshotAsync()
                    return
                }
                if probe.failedError != nil || probe.completedSummary != nil || probe.title != nil {
                    self.book.applyEnrichment(
                        title: probe.title,
                        lastWords: nil,
                        failedError: probe.failedError,
                        completedSummary: probe.completedSummary,
                        forKey: key,
                        nowMs: now
                    )
                    self.reproject(nowMs: now)
                    self.saveSnapshotAsync()
                    if self.book.sessions[key]?.status.isReady == true {
                        self.releaseTranscriptWatcher(for: key)
                    }
                }
            }
        }
    }

    private func attachTranscriptWatcherIfNeeded(key: SessionKey, agent: AgentID, sessionID: String, cwd: String, fileURL: URL) {
        guard transcriptWatchers[key] == nil else { return }
        let fd = Darwin.open(fileURL.path, O_EVTONLY | O_NOFOLLOW)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: ioQueue
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedTranscriptProbe(key: key, agent: agent, sessionID: sessionID, cwd: cwd)
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        transcriptWatchers[key] = source
        source.resume()
    }

    private func scheduleDebouncedTranscriptProbe(key: SessionKey, agent: AgentID, sessionID: String, cwd: String) {
        transcriptDebounceTasks[key]?.cancel()
        transcriptDebounceTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.transcriptDebounceTasks.removeValue(forKey: key)
            self.probeSingleWorkingSession(key: key, agent: agent, sessionID: sessionID, cwd: cwd)
        }
    }

    private func found(_ agents: [AgentConnection], _ cli: HookInstaller.CLISymlinkState) {
        connections = agents
        cliSymlinkState = cli
        guard !settings.greeted else { return }
        updateSetting { $0.greeted = true }
        guard !settings.dismissedSetup, !agents.contains(where: { $0.state == .installed || $0.state.isNeedsUpdate }) else { return }
        onFirstLaunch?()
    }

    package func refreshConnections() {
        ioQueue.async { [installer, db] in
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            let cliState = installer.inspectCLISymlink()
            Task { @MainActor [weak self] in
                self?.found(conns, cliState)
            }
        }
    }

    private func reproject(nowMs: Int64) {
        syncProcessWatchers()
        settleFinishedTurns(nowMs: nowMs)

        let next = book.project(discoveredProcesses: discoveredProcesses, nowMs: nowMs)
        if next != projection {
            projection = next
            if selectedReviewed == nil {
                if let key = selectedKey, !next.items.contains(where: { $0.record.key == key }) {
                    selectedKey = next.items.first?.record.key
                } else if selectedKey == nil {
                    selectedKey = next.items.first?.record.key
                }
            }
        }
        syncSelectedDiff()

        let frontKey = frontmostMatchingSessionKey(in: next)
        let (toPost, withdraw) = planner.plan(
            projection: next,
            settings: settings,
            frontmostSessionKey: frontKey,
            resultsOnScreen: resultsOnScreen,
            nowMs: nowMs
        )
        notifications.deliver(
            toPost,
            withdrawIDs: withdraw,
            settings: settings,
            nowMs: nowMs
        )
    }

    /// A window behind another app, or on a screen nobody looks at, tells nobody anything.
    package var resultsOnScreen: Bool {
        NSApp.isActive && (panelOpen || isWorkbenchOnScreen?() == true)
    }

    private func frontmostMatchingSessionKey(in proj: InboxProjection) -> SessionKey? {
        guard let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        let matching = proj.items.filter { $0.record.landing.hostBundleID == frontBundle && !$0.record.closed }
        return matching.count == 1 ? matching[0].record.key : nil
    }

    private func startBackgroundLoops() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                let baseSec: UInt64 = (self.panelOpen || self.workbenchOpen) ? 5 : 30
                let sleepSec = lowPower ? baseSec * 2 : baseSec
                try? await Task.sleep(for: .seconds(sleepSec))
                guard !Task.isCancelled, !self.displayAsleep else { continue }
                let now = self.nowMs()
                self.updateBook { _ = $0.tick(nowMs: now) }
                self.reproject(nowMs: now)
                if let db = self.db, now - self.lastPruneMs > 3_600_000 {
                    self.lastPruneMs = now
                    self.tellOfRecovery()
                    self.ioQueue.async { db.prune(nowMs: now) }
                }
            }
        }

        processScanTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let seconds = self.scanIntervalSec * (ProcessInfo.processInfo.isLowPowerModeEnabled ? 2 : 1)
                // Less often while nothing starts or stops; a scan that finds a difference sets it back.
                self.scanIntervalSec = min(60, self.scanIntervalSec + 10)
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, !self.displayAsleep else { continue }
                self.scanProcesses()
            }
        }

        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                try? await Task.sleep(for: .seconds(lowPower ? 30 : 15))
                guard !Task.isCancelled, !self.displayAsleep else { continue }
                self.runActiveWatchdogPass()
            }
        }
    }

    private func moveSelection(delta: Int, inWorkbench: Bool) {
        func next<T: Equatable>(_ list: [T], after current: T?) -> T? {
            guard let index = current.flatMap(list.firstIndex(of:)) else { return list.first }
            return list[max(0, min(list.count - 1, index + delta))]
        }
        if inWorkbench {
            if let entry = next(windowEntries, after: selectedEntry) { select(entry) }
        } else {
            popoverKey = next(popoverItems.map(\.record.key), after: popoverItem?.record.key)
        }
    }

    /// Acting on the selected session moves to the next one; acting on any other leaves the selection alone.
    private func advanceSelectionAfterAction(actedOn key: SessionKey) {
        func neighbour(in items: [InboxItem]) -> SessionKey? {
            let keys = items.map(\.record.key)
            guard let index = keys.firstIndex(of: key) else { return nil }
            return index + 1 < keys.count ? keys[index + 1] : (index > 0 ? keys[index - 1] : nil)
        }
        if selectedKey == key { selectedKey = neighbour(in: visibleItems) }
        if popoverKey == key { popoverKey = neighbour(in: popoverItems) }
    }

    private func handleNotificationAction(_ action: NotificationManager.BannerAction, key: SessionKey?) {
        guard isLoaded else {
            waitingBannerAction = (action, key)
            return
        }
        let item = projection.items.first { $0.record.key == key }
        switch action {
        case .dismissWait, .markSeen:
            if let key { dismissOrMarkSeen(key) }
        case .markAllSeen:
            markAllSeen()
        case .goToTerminal:
            guard let item, item.landingPlan.canJump else {
                openInWorkbench(key: item?.record.key, tab: .summary)
                return
            }
            jumpToSession(item)
        case .open:
            if let item, item.record.status.isWaiting, item.landingPlan.canJump {
                jumpToSession(item)
            } else if item == nil, let turn = historyTurns.first(where: { $0.key == key }) {
                openReviewedInWorkbench(turn)
            } else {
                // Several results in one banner: the one that failed first, else the newest.
                let ready = projection.items.filter { $0.record.status.isReady }
                let first = ready.first { $0.record.status.outcome?.failed == true } ?? ready.first
                openInWorkbench(key: (item ?? (key == nil ? first : nil))?.record.key, tab: .summary)
            }
        }
    }

    private func report(_ failures: [AgentID: String]) {
        defer { if let connectionProblem, panelOpen { showToast(connectionProblem, untilSeen: true) } }
        connectionProblem = failures.isEmpty ? nil : failures.map { l10n.connectionFailed($0.key.displayName, $0.value) }.sorted().joined(separator: "\n")
    }

    private func applyShortcut() {
        shortcut.configure(
            enabled: settings.shortcutEnabled,
            preset: settings.shortcut,
            custom: settings.customShortcut
        ) { [weak self] in
            self?.onTogglePanel?()
        }
        shortcutConflict = shortcut.registrationFailed
    }

    /// `untilSeen`: the popover may be gone by now, so the message waits for the next time it is open.
    package func showToast(_ text: String, allowUndo: Bool = false, untilSeen: Bool = false, onSeen: (@MainActor @Sendable () -> Void)? = nil) {
        toastMessage = text
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        toastAllowsUndo = allowUndo
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .seconds(allowUndo || untilSeen ? 4.0 : 2.5))
                guard !Task.isCancelled else { return }
            } while untilSeen && self?.resultsOnScreen == false
            self?.toastMessage = nil
            self?.toastAllowsUndo = false
            onSeen?()
        }
    }

    /// Only appends: other events may sit before this one unread, so the cursor moves as they are read.
    private func persistLocalEvent(_ ev: PulseEvent) {
        guard let db else { return }
        ioQueue.async { [weak self] in
            guard (try? db.appendEvent(ev)) != nil else { return }
            Task { @MainActor [weak self] in self?.ingestNewEvents() }
        }
    }

    private func saveReviewed(_ turns: [ReviewedTurn]) {
        changeHistory { db in for turn in turns { try? db.saveReviewedTurn(turn) } }
    }

    private func deleteReviewed(_ ids: Set<String>) {
        changeHistory { db in for id in ids { db.deleteReviewedTurn(id: id) } }
    }

    private func changeHistory(_ change: @escaping @Sendable (SQLiteStore) -> Void) {
        guard let db else { return }
        let query = Self.query(filterText), glance = Self.query(popoverFilterText)
        ioQueue.async {
            change(db)
            let updated = (try? db.searchReviewedTurns(query: query, limit: 150)) ?? []
            let glanced = glance == query ? updated : (try? db.searchReviewedTurns(query: glance, limit: 150)) ?? []
            Task { @MainActor [weak self] in
                guard let self else { return }
                if Self.query(self.popoverFilterText) == glance { self.popoverHistory = glanced }
                guard Self.query(self.filterText) == query else { return }
                self.historyTurns = updated
                // An open history entry follows its saved self (its changes may have arrived since).
                if let open = self.selectedReviewed, let fresh = updated.first(where: { $0.id == open.id }) {
                    self.selectedReviewed = fresh
                }
            }
        }
    }

    private func saveSnapshotAsync() {
        guard let db else { return }
        let sessions = book.allSessions
        let callers = book.serializedSubagentCallers
        let seq = lastAppliedSeq
        ioQueue.async {
            try? db.saveSnapshot(sessions: sessions, lastSeq: seq, subagentCallers: callers)
        }
    }

    /// Saves the restored snapshot after local `pulse.*` events have been appended on `ioQueue`, advancing
    /// `last_applied_seq` past contiguous local events so restarting immediately after Undo never replays `pulse.seen`.
    private func saveSnapshotAdvancingLocalEventsAsync() {
        guard let db else { return }
        let sessions = book.allSessions
        let callers = book.serializedSubagentCallers
        let baseSeq = lastAppliedSeq
        ioQueue.async { [weak self] in
            var seq = baseSeq
            if let tail = try? db.readAllEvents(afterSeq: baseSeq) {
                for ev in tail {
                    guard ev.eventName.hasPrefix("pulse.") else { break }
                    seq = max(seq, ev.seq)
                }
            }
            try? db.saveSnapshot(sessions: sessions, lastSeq: seq, subagentCallers: callers)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastAppliedSeq = max(self.lastAppliedSeq, seq)
            }
        }
    }

    private static func findBarTextView(in view: NSView) -> NSTextView? {
        if let tv = view as? NSTextView, tv.usesFindBar { return tv }
        for sub in view.subviews {
            if let found = findBarTextView(in: sub) { return found }
        }
        return nil
    }

    private func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func loadSettings(from dir: URL) -> PulseSettings {
        let url = dir.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PulseSettings.self, from: data)
        else { return PulseSettings() }
        return decoded
    }

    private static func saveSettings(_ settings: PulseSettings, to dir: URL) {
        try? SQLiteStore.ensurePrivateDirectory(dir)
        let url = dir.appendingPathComponent("settings.json")
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
