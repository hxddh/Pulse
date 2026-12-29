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
    package var selectedKey: SessionKey?
    package var selectedReviewed: ReviewedTurn?
    package var isPinned: Bool = false
    package var workbenchOpen: Bool = false
    package var workbenchPinned: Bool = false
    package var activeTab: DetailTab = .summary
    package private(set) var selectedDiff: TurnDiff?
    package var selectedDiffFile: String?
    package var quietExpanded: Bool = false
    package var reviewedExpanded: Bool = false
    package var isFiltering: Bool = false
    package var filterText: String = ""
    package var historySearchQuery: String = ""
    package private(set) var historyTurns: [ReviewedTurn] = []
    package private(set) var diffHunkNonce: Int = 0
    package private(set) var diffHunkDelta: Int = 0
    package var diffHunkCurrent: Int = 0
    package var diffHunkTotal: Int = 0
    package private(set) var diffScrollToFileNonce: Int = 0
    package private(set) var diffScrollToFilePath: String?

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
    package private(set) var settings: PulseSettings = PulseSettings()
    package private(set) var loginItemStatus: LoginItemStatus = .disabled
    package private(set) var notificationAuth: NotificationAuthState = .unknown
    package private(set) var shortcutConflict: Bool = false
    package private(set) var toastMessage: String?
    package private(set) var toastAllowsUndo: Bool = false
    package private(set) var rowNotice: (key: SessionKey, text: String)?
    package var panelOpen: Bool = false

    package var canUndo: Bool { !undoStack.isEmpty }

    // MARK: - Callbacks Wired by AppDelegate

    package var onTogglePanel: (() -> Void)?
    package var onOpenPanel: ((_ selectKey: SessionKey?) -> Void)?
    package var onClosePanel: (() -> Void)?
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
    private var transcriptDebounceTasks: [SessionKey: Task<Void, Never>] = [:]
    private var planner = NotificationPlanner()
    private var tickTask: Task<Void, Never>?
    private var processScanTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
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
        notifications.configure()
        notificationAuth = notifications.authState

        applyShortcut()

        // Seed launcher, inspect agent connections and CLI symlink off-main.
        ioQueue.async { [installer, db] in
            installer.seedLauncher()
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
                self?.connections = conns
                self?.cliSymlinkState = cliState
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
        // Persist final snapshot cleanly on quit.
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
        notificationAuth = notifications.authState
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

    package var visibleItems: [InboxItem] {
        let needle = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            return projection.items.filter { item in
                let hay = [
                    item.record.displayTitle,
                    item.record.projectName ?? "",
                    item.record.branch ?? "",
                    item.record.agent.displayName,
                    item.record.agent.rawValue,
                    item.record.currentPrompt ?? "",
                ].joined(separator: " ").lowercased()
                return hay.contains(needle)
            }
        }
        let active = projection.activeItems
        if active.isEmpty || quietExpanded {
            return projection.items
        }
        return active
    }

    package struct ProjectGroup: Identifiable, Sendable {
        package let id: String
        package let name: String
        package let items: [InboxItem]
    }

    package var groupedVisibleItems: [ProjectGroup] {
        var order: [String] = []
        var map: [String: [InboxItem]] = [:]
        for item in visibleItems {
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
        if !isPinned { onClosePanel?() }
        onOpenWorkbench?(key ?? selectedKey, tab)
    }

    package func openReviewedInWorkbench(_ turn: ReviewedTurn) {
        selectReviewed(turn)
        if !isPinned { onClosePanel?() }
        onOpenWorkbench?(nil, .summary)
    }

    package func setActiveTab(_ tab: DetailTab) {
        activeTab = tab
    }

    package func clearFilter() {
        filterText = ""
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

    package func scrollToDiffFile(_ path: String) {
        selectedDiffFile = path
        diffScrollToFilePath = path
        diffScrollToFileNonce &+= 1
    }

    package func searchHistory(_ query: String) {
        historySearchQuery = query
        guard let db else { return }
        let q = query
        ioQueue.async {
            let results = (try? db.searchReviewedTurns(query: q, limit: 150)) ?? []
            Task { @MainActor [weak self] in
                guard let self, self.historySearchQuery == q else { return }
                self.historyTurns = results
            }
        }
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
    }

    package var changesState: ChangesState {
        guard let turn = selectedTurn else {
            return .noFinishedTurn(working: selectedItem.map { $0.record.status.isWorking || $0.record.status.isWaiting } ?? false)
        }
        if let selectedDiff, loadedTurn == turn { return .measured(selectedDiff) }
        if readingTurns.contains(turn) || loadingRecord { return .reading }
        if unreadableTurns.contains(turn) { return .unreadable }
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
            let turn = TurnRef(key: session.key, endedAtMs: outcome.endedAtMs)
            guard settledTurns.insert(turn).inserted else { continue }
            // Git is read as the turn ends or not at all: later, the folder may hold someone else's work.
            guard nowMs - outcome.endedAtMs <= Self.promptMeasureMs else { continue }
            if outcome.diffSummary == nil { measure(turn, late: false) }
            enrich(turn, agent: session.agent, sessionID: session.sessionID, cwd: session.cwd)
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
        diffHunkCurrent = 0
        diffHunkTotal = 0
        loadingRecord = false
        guard let turn, let db else { return }
        loadingRecord = true
        ioQueue.async {
            let loaded = try? db.loadDiff(forKey: turn.key, endedAtMs: turn.endedAtMs)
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
            case .exact:
                if isReady { markSeen(key) }
                if !isPinned { onClosePanel?() }
            case .window:
                if isReady { markSeen(key) }
                showRowNotice(key: key, text: l10n.isZh ? "已定位项目窗口" : "Focused project window")
                if !isPinned { onClosePanel?() }
            case .appOnly(let triedAutomation):
                // Do NOT auto-mark-seen on coarse app-only activation; user may still need to locate the tab.
                let msg = triedAutomation
                    ? (l10n.isZh ? "已打开应用——可在系统设置「自动化 / 辅助功能」允许 Pulse 精准定位" : "Opened app — allow Automation/Accessibility in System Settings for exact focus")
                    : (l10n.isZh ? "已打开应用" : "Opened app")
                showRowNotice(key: key, text: msg)
                if !isPinned { onClosePanel?() }
            case .failed:
                showRowNotice(key: key, text: l10n.isZh ? "未能定位窗口，正在重新扫描" : "Could not reach window — rescanning")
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

    package func archiveSession(_ key: SessionKey) {
        guard let item = projection.items.first(where: { $0.record.key == key }) else { return }
        if let preSnapshot = book.sessions[key] {
            pushUndo(UndoEntry(snapshots: [preSnapshot], reviewedIDs: []))
        }
        let now = nowMs()
        let ev = PulseEvent(
            tsMs: now,
            agent: item.record.agent,
            kind: .archive,
            eventName: "pulse.archive",
            sessionID: item.record.sessionID,
            cwd: item.record.cwd
        )
        book.apply(ev)
        persistLocalEvent(ev)
        advanceSelectionAfterAction(actedOn: key)
        reproject(nowMs: now)
        saveSnapshotAsync()
        showToast(l10n.isZh ? "已归档会话" : "Session archived", allowUndo: true)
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
            // Append a durable `.restore` marker so event-tail replay after restart never undoes our undo!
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
        saveSnapshotAsync()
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
        saveSnapshotAsync()
        showToast(l10n.undoneToast, allowUndo: false)
    }

    package func openDiffFileInEditor(_ relativePath: String, line: Int? = nil) {
        guard let diff = selectedDiff else { return }
        let rootURL = URL(fileURLWithPath: diff.repoRoot, isDirectory: true).standardizedFileURL
        let fileURL = rootURL.appendingPathComponent(relativePath).standardizedFileURL
        guard fileURL.path.hasPrefix(rootURL.path + "/") || fileURL.path == rootURL.path else { return }
        let hostBundle = selectedItem?.record.landing.hostBundleID
        let prefBundle = settings.preferredEditorBundle
        Task {
            let opened = await terminalFocus.openFileInRunningEditor(
                filePath: fileURL.path,
                line: line,
                preferredHostBundle: hostBundle,
                settingsPreferredBundle: prefBundle
            )
            if opened {
                if !isPinned { onClosePanel?() }
            } else {
                showToast(l10n.noRunningEditorToast)
            }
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

    package func copySelectedText() {
        if let reviewed = selectedReviewed {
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
        guard let item = selectedItem else { return }
        let text: String
        switch item.record.status {
        case .waiting(let w):
            text = w.prompt.isEmpty ? l10n.waitLabel(w.kind) : w.prompt
        case .ready(let o):
            if activeTab == .diff, let diff = selectedDiff, !diff.unifiedPatch.isEmpty {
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

    // MARK: - Keyboard Navigation (Scoped to Active Surface)

    package func handleKeyDown(_ event: NSEvent, inWorkbench: Bool) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        let editingTextField = (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true

        if keyCode == 53 { // Esc
            if isFiltering || !filterText.isEmpty {
                clearFilter()
                return true
            }
            if inWorkbench {
                return false
            } else {
                onClosePanel?()
                return true
            }
        }
        if flags == .command && chars == "w" {
            if inWorkbench { onCloseWorkbench?() } else { onClosePanel?() }
            return true
        }
        if flags == .command && chars == "," {
            if !inWorkbench { onClosePanel?() }
            onOpenSettings?(nil)
            return true
        }
        if flags == .command && chars == "z" && !editingTextField {
            if canUndo {
                undoLastAction()
                return true
            }
        }
        if flags == .command && chars == "p" {
            if inWorkbench { toggleWorkbenchPinned() } else { togglePinned() }
            return true
        }
        if flags == .command && chars == "r" {
            refreshAll()
            return true
        }
        if flags == .command && (chars == "d" || keyCode == 51) && !editingTextField {
            if let key = selectedItem?.record.key {
                dismissOrMarkSeen(key)
            }
            return true
        }
        if flags == .command && chars == "y" {
            openInWorkbench(key: selectedKey, tab: .diff)
            return true
        }
        if flags == .command && chars == "c" {
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
                return false
            }
            copySelectedText()
            return true
        }

        if editingTextField {
            if !inWorkbench && flags.isEmpty && (keyCode == 126 || keyCode == 125) {
                moveSelection(delta: keyCode == 126 ? -1 : 1)
                return true
            }
            return false
        }

        if flags.isEmpty {
            if chars == "/" {
                isFiltering = true
                return true
            }
            if inWorkbench && activeTab == .diff {
                if chars == "]" {
                    jumpDiffHunk(delta: 1)
                    return true
                }
                if chars == "[" {
                    jumpDiffHunk(delta: -1)
                    return true
                }
            }
            switch keyCode {
            case 126: // Up
                moveSelection(delta: -1)
                return true
            case 125: // Down
                moveSelection(delta: 1)
                return true
            case 49: // Space -> open Workbench for current item
                if !inWorkbench {
                    openInWorkbench(key: selectedItem?.record.key, tab: nil)
                    return true
                }
            case 36, 76: // Return -> jump to terminal
                if let item = selectedItem {
                    jumpToSession(item)
                    return true
                }
            default:
                break
            }
        }
        return false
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
        updateSetting { $0.launchAtLogin = (loginItemStatus == .enabled || loginItemStatus == .requiresApproval) }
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
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            notifications.refreshAuthorization()
            notificationAuth = notifications.authState
        }
    }

    package func toggleAgentConnection(_ agent: AgentID, install: Bool) {
        guard !isInstallingHooks else { return }
        isInstallingHooks = true
        ioQueue.async { [installer, db] in
            let _ = install ? installer.install(agent) : installer.uninstall(agent)
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections = conns
                self.isInstallingHooks = false
                if install && self.notificationAuth == .notDetermined {
                    self.requestNotificationPermission()
                }
            }
        }
    }

    package func connectAllPresent() {
        guard !isInstallingHooks else { return }
        isInstallingHooks = true
        ioQueue.async { [installer, db] in
            _ = installer.installAllPresent()
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections = conns
                self.isInstallingHooks = false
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
        ioQueue.async { [installer, db] in
            _ = installer.uninstallAll()
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connections = conns
                self.isInstallingHooks = false
                self.updateSetting { $0.dismissedSetup = true }
            }
        }
    }

    package func runConnectionTest() {
        let launcher = installer.launcherURL
        let dir = directory
        Task {
            guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
                connectionTestResult = l10n.isZh ? "尚未安装启动器，请先连接任意 Agent" : "Launcher not installed yet — connect an agent first"
                return
            }
            let out = await AsyncProcess.run(executableURL: launcher, arguments: ["--ping"], timeoutSeconds: 3.0)
            let pingFile = dir.appendingPathComponent("hook-ping")
            if out.status == 0 && FileManager.default.fileExists(atPath: pingFile.path) {
                connectionTestResult = l10n.isZh ? "连接正常——Hook 可到达 Pulse" : "Connected — hook reaches Pulse"
            } else {
                connectionTestResult = l10n.isZh ? "Hook 无法到达 Pulse，请把 Pulse 放入「应用程序」" : "Hook could not reach Pulse — move Pulse to Applications"
            }
        }
    }

    package func copyDiagnosticsReport() {
        let diag = db?.diagnostics() ?? StoreDiagnostics()
        var lines: [String] = [
            "Pulse \(PulseVersion.displayVersion) (\(PulseVersion.distributionChannel), \(PulseVersion.gitCommit))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Events stored: \(diag.eventCount), lastSeq: \(diag.lastSeq), dbBytes: \(diag.databaseBytes)",
            "Accessibility trusted: \(TerminalFocus.isAccessibilityTrusted())",
            "Agents:",
        ]
        for conn in connections where conn.presentOnMac || conn.state != .notInstalled {
            lines.append("  - \(conn.agent.rawValue): \(conn.state)\(conn.caveat.map { " (\($0))" } ?? "")")
        }
        lines.append("Sessions (\(projection.items.count)):")
        for item in projection.items {
            lines.append("  - \(item.record.agent.rawValue) [\(item.record.key.shortDigest)] prio=\(item.record.status.priority) landing=\(item.landingPlan.precision.rawValue)")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        showToast(l10n.copiedToast)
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
                self.lastAppliedSeq = lastSeq
                let now = self.nowMs()
                self.updateBook { book in
                    for ev in tail { book.apply(ev) }
                    _ = book.tick(nowMs: now)
                }
                self.lastAppliedSeq = max(self.lastAppliedSeq, tail.last?.seq ?? 0)
                self.reproject(nowMs: now)
                self.scanProcesses()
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
                let working = Set(self.book.allSessions.filter(\.status.isWorking).map(\.key))
                let now = self.nowMs()
                self.updateBook { book in
                    // Pulse's own events were applied as the person acted; the log keeps them for a restart.
                    for ev in fresh where !ev.eventName.hasPrefix("pulse.") { book.apply(ev) }
                    _ = book.tick(nowMs: now)
                }
                self.lastAppliedSeq = last.seq
                self.reproject(nowMs: now)
                self.saveSnapshotAsync()
                for session in self.book.allSessions where session.status.isWorking && !working.contains(session.key) {
                    self.readBranch(of: session)
                }
            }
        }
    }

    private func readBranch(of session: SessionRecord) {
        let key = session.key, cwd = session.cwd
        guard !cwd.isEmpty else { return }
        ioQueue.async {
            guard let branch = GitDiffEngine.quickBranch(cwd: cwd) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.book.setBranch(branch, forKey: key)
                self.reproject(nowMs: self.nowMs())
            }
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
        // Its last events may still be on their way in: read them before saying it is gone.
        ingestNewEvents()
        ioQueue.async { [weak self] in
            Task { @MainActor [weak self] in self?.finishProcessExit(pid: pid) }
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
        if let task = transcriptDebounceTasks.removeValue(forKey: key) {
            task.cancel()
        }
    }

    private func probeSingleWorkingSession(key: SessionKey, agent: AgentID, sessionID: String, cwd: String) {
        ioQueue.async { [weak self] in
            guard let probe = TranscriptEnricher.probeActiveRun(agent: agent, sessionID: sessionID, cwd: cwd) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let current = self.book.sessions[key], current.status.isWorking else {
                    self.releaseTranscriptWatcher(for: key)
                    return
                }

                self.attachTranscriptWatcherIfNeeded(key: key, agent: agent, sessionID: sessionID, cwd: cwd, fileURL: probe.fileURL)

                let now = self.nowMs()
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

    private func refreshConnections() {
        ioQueue.async { [installer, db] in
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            let cliState = installer.inspectCLISymlink()
            Task { @MainActor [weak self] in
                self?.connections = conns
                self?.cliSymlinkState = cliState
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
            panelOpen: panelOpen || workbenchOpen,
            nowMs: nowMs
        )
        notifications.deliver(
            toPost,
            withdrawIDs: withdraw,
            settings: settings,
            nowMs: nowMs
        )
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
                if let db = self.db {
                    self.ioQueue.async { db.prune(nowMs: now) }
                }
            }
        }

        processScanTask = Task { [weak self] in
            var intervalSec: UInt64 = 25
            while !Task.isCancelled {
                guard let self else { break }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                try? await Task.sleep(for: .seconds(lowPower ? intervalSec * 2 : intervalSec))
                guard !Task.isCancelled, !self.displayAsleep else { continue }
                let prevCount = self.discoveredProcesses.count
                self.scanProcesses()
                intervalSec = (self.discoveredProcesses.count == prevCount)
                    ? min(180, intervalSec * 2)
                    : 25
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

    private func moveSelection(delta: Int) {
        let list = visibleItems
        guard !list.isEmpty else { return }
        if let current = selectedKey, let idx = list.firstIndex(where: { $0.record.key == current }) {
            let nextIdx = max(0, min(list.count - 1, idx + delta))
            select(list[nextIdx].record.key)
        } else {
            select(list[0].record.key)
        }
    }

    private func advanceSelectionAfterAction(actedOn key: SessionKey) {
        let list = visibleItems
        if let idx = list.firstIndex(where: { $0.record.key == key }) {
            if idx + 1 < list.count {
                selectedKey = list[idx + 1].record.key
            } else if idx > 0 {
                selectedKey = list[idx - 1].record.key
            } else {
                selectedKey = nil
            }
        }
    }

    private func handleNotificationAction(_ action: NotificationManager.BannerAction, key: SessionKey?) {
        switch action {
        case .dismissWait, .markSeen:
            if let key { dismissOrMarkSeen(key) }
        case .markAllSeen:
            markAllSeen()
        case .openOrJump:
            if let key, let item = projection.items.first(where: { $0.record.key == key }) {
                if item.record.status.isWaiting && item.landingPlan.precision == .exact {
                    jumpToSession(item)
                } else {
                    openInWorkbench(key: key, tab: .summary)
                }
            } else {
                openInWorkbench(key: nil, tab: .summary)
            }
        }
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

    package func showToast(_ text: String, allowUndo: Bool = false) {
        toastMessage = text
        toastAllowsUndo = allowUndo
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(allowUndo ? 4.0 : 2.5))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
            self?.toastAllowsUndo = false
        }
    }

    private func showRowNotice(key: SessionKey, text: String) {
        rowNotice = (key, text)
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.rowNotice = nil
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
        let query = historySearchQuery
        ioQueue.async {
            change(db)
            let updated = (try? db.searchReviewedTurns(query: query, limit: 150)) ?? []
            Task { @MainActor [weak self] in
                guard let self, self.historySearchQuery == query else { return }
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
