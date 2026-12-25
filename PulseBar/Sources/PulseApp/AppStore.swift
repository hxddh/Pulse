import AppKit
import Darwin
import Foundation
import Observation
import PulseKit

package enum DetailTab: String, CaseIterable, Sendable {
    case summary
    case diff
    case terminal
}

/// Single unidirectional `@MainActor @Observable` store for the entire Pulse application.
/// All SQLite I/O, process scanning, Git diffing, transcript enrichment, terminal bridging, and hook installation run off-main.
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
    package private(set) var loadingDiff: Bool = false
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

    // Actionable Cockpit State
    package private(set) var pendingDecisions: [SessionKey: DecisionRequest] = [:]
    package private(set) var queuedPrompts: [SessionKey: QueuedPrompt] = [:]
    package private(set) var terminalOutput: String = ""
    package private(set) var terminalError: String?
    package private(set) var loadingTerminal: Bool = false
    package private(set) var busyGitAction: Bool = false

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
        let reviewedKeys: Set<SessionKey>
    }

    package let l10n = L10n()
    package let directory: URL
    private let ioQueue = DispatchQueue(label: "io.github.hxddh.pulse.io", qos: .userInitiated)
    private var db: SQLiteStore?
    private let wakeSocket: WakeSocketServer
    private let decisionServer: DecisionBridgeServer
    private let installer: HookInstaller
    private let terminalFocus = TerminalFocus()
    private let terminalBridge = TerminalBridge()
    private let notifications = NotificationManager()
    private let shortcut = GlobalShortcut()

    private var book = SessionBook()
    private var lastAppliedSeq: Int64 = 0
    private var discoveredProcesses: [DiscoveredProcess] = []
    private var baselines: [SessionKey: GitBaseline] = [:]
    private var measuredTurns: Set<String> = []
    private var undoStack: [UndoEntry] = []
    private var pidWatchers: [Int32: DispatchSourceProcess] = [:]
    private var transcriptWatchers: [SessionKey: DispatchSourceFileSystemObject] = [:]
    private var transcriptDebounceTasks: [SessionKey: Task<Void, Never>] = [:]
    private var planner = NotificationPlanner()
    private var tickTask: Task<Void, Never>?
    private var processScanTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var terminalPeekTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var displayAsleep = false

    package init(directory: URL = SQLiteStore.defaultDirectory()) {
        self.directory = directory
        self.wakeSocket = WakeSocketServer(directory: directory)
        self.decisionServer = DecisionBridgeServer(directory: directory)
        let loaded = Self.loadSettings(from: directory)
        self.settings = loaded
        self.installer = HookInstaller(
            pulseDirectory: directory,
            interactiveApproval: loaded.interactiveApproval,
            approvalTimeoutSec: loaded.approvalTimeoutSec
        )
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
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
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

        // Synchronous interactive approval bridge (AF_UNIX SOCK_STREAM).
        _ = decisionServer.start(
            onRequest: { [weak self] request in
                Task { @MainActor [weak self] in
                    self?.handleIncomingDecisionRequest(request)
                }
            },
            onDisconnect: { [weak self] requestID in
                Task { @MainActor [weak self] in
                    self?.handleDecisionDisconnect(id: requestID)
                }
            }
        )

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
        terminalPeekTask?.cancel()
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
        decisionServer.stop()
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

    package func bridgeCapability(for item: InboxItem) -> BridgeCapability {
        TerminalBridge.capability(for: item.record.landing)
    }

    package func select(_ key: SessionKey?, tab: DetailTab? = nil) {
        let changed = (selectedKey != key) || (selectedReviewed != nil)
        selectedReviewed = nil
        selectedKey = key
        if let tab { activeTab = tab }
        if changed {
            selectedDiff = nil
            selectedDiffFile = nil
            diffHunkCurrent = 0
            diffHunkTotal = 0
            terminalOutput = ""
            terminalError = nil
        }
        loadDiffForSelected()
        updateTerminalPeekLoop()
    }

    package func selectReviewed(_ turn: ReviewedTurn) {
        selectedReviewed = turn
        selectedKey = nil
        selectedDiff = nil
        selectedDiffFile = nil
        diffHunkCurrent = 0
        diffHunkTotal = 0
        if activeTab == .terminal { activeTab = .summary }
        loadDiffForKey(turn.key)
        updateTerminalPeekLoop()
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
        if tab == .diff {
            if selectedDiff == nil { loadDiffForSelected() }
        }
        updateTerminalPeekLoop()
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

    // MARK: - Interactive Permission Decisions (Sync Hook Bridge)

    package func approveDecision(for key: SessionKey, reason: String? = nil) {
        guard let req = pendingDecisions.removeValue(forKey: key) else { return }
        _ = decisionServer.respond(id: req.id, action: .allow, reason: reason)
        showToast(l10n.isZh ? "已批准权限请求" : "Permission approved")
    }

    package func denyDecision(for key: SessionKey, reason: String? = nil) {
        guard let req = pendingDecisions.removeValue(forKey: key) else { return }
        let msg = reason ?? (l10n.isZh ? "已在 Pulse 中拒绝" : "Denied from Pulse")
        _ = decisionServer.respond(id: req.id, action: .deny, reason: msg)
        showToast(l10n.isZh ? "已拒绝权限请求" : "Permission denied")
    }

    package func respondToDecision(id: String, allow: Bool) {
        if let entry = pendingDecisions.first(where: { $0.value.id == id }) {
            pendingDecisions.removeValue(forKey: entry.key)
        }
        let reason = allow ? nil : (l10n.isZh ? "已在 Pulse 通知中拒绝" : "Denied from Pulse notification")
        _ = decisionServer.respond(id: id, action: allow ? .allow : .deny, reason: reason)
        showToast(allow ? (l10n.isZh ? "已批准" : "Approved") : (l10n.isZh ? "已拒绝" : "Denied"))
    }

    private func handleIncomingDecisionRequest(_ request: DecisionRequest) {
        pendingDecisions[request.sessionKey] = request
        reproject(nowMs: nowMs())
    }

    private func handleDecisionDisconnect(id: String) {
        if let entry = pendingDecisions.first(where: { $0.value.id == id }) {
            pendingDecisions.removeValue(forKey: entry.key)
        }
    }

    // MARK: - Opt-In Terminal Bridge (Live Peek, Follow-Up, Queued Next Prompt, Interrupt, Worktree Spawn)

    package func refreshTerminalOutputNow() {
        guard settings.terminalControlEnabled,
              let item = selectedItem,
              !item.record.closed
        else { return }
        let key = item.record.key
        let landing = item.record.landing
        loadingTerminal = terminalOutput.isEmpty
        Task {
            let res = await terminalBridge.captureOutput(landing: landing, lines: 55)
            guard self.selectedItem?.record.key == key else { return }
            self.loadingTerminal = false
            switch res {
            case .success(let text):
                self.terminalOutput = text
                self.terminalError = nil
            case .failure(let err):
                self.terminalError = err.localizedDescription
            }
        }
    }

    package func sendFollowUp(to key: SessionKey, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let item = projection.items.first(where: { $0.record.key == key })
        else { return }
        guard settings.terminalControlEnabled else {
            showToast(l10n.isZh ? "请先在设置中启用「终端控制桥」" : "Enable Terminal Control Bridge in Settings first")
            return
        }
        let landing = item.record.landing
        Task {
            let res = await terminalBridge.sendInput(trimmed, landing: landing, pressEnter: true)
            switch res {
            case .success:
                showToast(l10n.isZh ? "已发送到会话" : "Sent to session")
                if self.activeTab == .terminal {
                    try? await Task.sleep(for: .milliseconds(350))
                    self.refreshTerminalOutputNow()
                }
            case .failure(let err):
                showToast(err.localizedDescription)
            }
        }
    }

    package func queueNextPrompt(for key: SessionKey, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let prompt = QueuedPrompt(sessionKey: key, text: trimmed, createdAtMs: nowMs())
        queuedPrompts[key] = prompt
        persistQueuedPromptsAsync()
        showToast(l10n.isZh ? "已入队，本轮完成后自动发送" : "Queued — will auto-send when turn finishes")
    }

    package func clearQueuedPrompt(for key: SessionKey) {
        guard queuedPrompts.removeValue(forKey: key) != nil else { return }
        persistQueuedPromptsAsync()
    }

    package func interruptSession(_ key: SessionKey) {
        guard settings.terminalControlEnabled,
              let item = projection.items.first(where: { $0.record.key == key })
        else { return }
        let landing = item.record.landing
        let pid = item.record.pid
        Task {
            let res = await terminalBridge.interrupt(landing: landing, pid: pid)
            switch res {
            case .success:
                showToast(l10n.isZh ? "已发送中止信号 (Ctrl-C)" : "Sent interrupt (Ctrl-C)")
            case .failure(let err):
                showToast(err.localizedDescription)
            }
        }
    }

    package func spawnWorktreeSession(repoPath: String, branchName: String, agent: AgentID) {
        guard !repoPath.isEmpty, !branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        busyGitAction = true
        Task {
            let wtRes = await GitDiffEngine.createWorktree(repoRoot: repoPath, branchName: branchName)
            switch wtRes {
            case .success(let worktreePath):
                let launchRes = await terminalBridge.launchAgentInWorktree(worktreePath: worktreePath, agent: agent)
                self.busyGitAction = false
                switch launchRes {
                case .success:
                    showToast(l10n.isZh ? "已创建 Worktree 并启动 \(agent.shortName)" : "Created worktree and launched \(agent.shortName)")
                case .failure:
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("cd \(JSONPatcher.shellQuote(worktreePath))", forType: .string)
                    showToast(l10n.isZh ? "Worktree 已创建，路径已复制" : "Worktree created — path copied to clipboard")
                }
            case .failure(let err):
                self.busyGitAction = false
                showToast("\(err)")
            }
        }
    }

    private func updateTerminalPeekLoop() {
        terminalPeekTask?.cancel()
        terminalPeekTask = nil
        guard workbenchOpen,
              activeTab == .terminal,
              settings.terminalControlEnabled,
              selectedItem != nil
        else { return }

        refreshTerminalOutputNow()
        terminalPeekTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                guard self.workbenchOpen, self.activeTab == .terminal, !self.displayAsleep else { break }
                self.refreshTerminalOutputNow()
            }
        }
    }

    private func dispatchQueuedPromptIfReady(for key: SessionKey) {
        guard settings.terminalControlEnabled,
              let queued = queuedPrompts[key],
              let session = book.sessions[key],
              case .ready(let outcome) = session.status,
              !outcome.failed,
              !session.closed
        else { return }
        guard TerminalBridge.capability(for: session.landing).isSupported else { return }

        queuedPrompts.removeValue(forKey: key)
        persistQueuedPromptsAsync()
        let landing = session.landing
        let promptText = queued.text

        Task {
            try? await Task.sleep(for: .milliseconds(450))
            let res = await terminalBridge.sendInput(promptText, landing: landing, pressEnter: true)
            switch res {
            case .success:
                showToast(l10n.isZh ? "已自动发送排队指令" : "Dispatched queued prompt")
            case .failure(let err):
                // Put it back if transient failure.
                self.queuedPrompts[key] = queued
                self.persistQueuedPromptsAsync()
                showToast(err.localizedDescription)
            }
        }
    }

    // MARK: - Safe Git Review Actions

    package func refreshSelectedDiff() {
        let key: SessionKey
        let cwd: String
        let sharedWith: [String]
        if let rev = selectedReviewed {
            key = rev.key
            cwd = rev.cwd
            sharedWith = []
        } else if let item = selectedItem {
            key = item.record.key
            cwd = item.record.cwd
            sharedWith = item.sharedFolderAgents
        } else {
            return
        }
        guard !cwd.isEmpty else { return }
        loadingDiff = true
        let baseline = baselines[key]
        let peerSessions = projection.items.compactMap { item -> GitDiffEngine.PeerWorktreeSession? in
            guard item.record.key != key, !item.record.cwd.isEmpty, item.record.cwd != cwd, !item.record.closed else {
                return nil
            }
            return GitDiffEngine.PeerWorktreeSession(agent: item.record.agent.shortName, cwd: item.record.cwd)
        }
        let dbRef = db
        let now = nowMs()
        Task {
            let diff = await GitDiffEngine.measureTurn(
                cwd: cwd,
                baseline: baseline,
                sharedWith: sharedWith,
                peerSessions: peerSessions,
                nowMs: now
            )
            self.loadingDiff = false
            if let diff {
                self.book.attachDiffSummary(diff.summary, branch: diff.branch, forKey: key)
                self.reproject(nowMs: self.nowMs())
                self.saveSnapshotAsync()
                if let dbRef {
                    self.ioQueue.async { try? dbRef.saveDiff(diff, forKey: key) }
                }
                if self.selectedKey == key || self.selectedReviewed?.key == key {
                    self.selectedDiff = diff
                }
            }
        }
    }

    package func stageDiffFile(_ relativePath: String, unstage: Bool = false) {
        guard settings.gitWriteActionsEnabled, let diff = selectedDiff else { return }
        busyGitAction = true
        let root = diff.repoRoot
        Task {
            let out = unstage
                ? await GitDiffEngine.unstageFile(repoRoot: root, relativePath: relativePath)
                : await GitDiffEngine.stageFile(repoRoot: root, relativePath: relativePath)
            self.busyGitAction = false
            if out.succeeded {
                showToast(unstage
                    ? (l10n.isZh ? "已取消暂存 \(relativePath)" : "Unstaged \(relativePath)")
                    : (l10n.isZh ? "已暂存 \(relativePath)" : "Staged \(relativePath)"))
                self.refreshSelectedDiff()
            } else {
                showToast(out.message)
            }
        }
    }

    package func revertDiffFile(_ file: DiffFile) {
        guard settings.gitWriteActionsEnabled, let diff = selectedDiff else { return }
        busyGitAction = true
        let root = diff.repoRoot
        let isUntracked = file.isUntracked
        Task {
            let out = await GitDiffEngine.revertFileWithSafetyStash(
                repoRoot: root,
                relativePath: file.path,
                isUntracked: isUntracked
            )
            self.busyGitAction = false
            if out.succeeded {
                let refHint = out.backupRef.map { " (\($0))" } ?? ""
                showToast(l10n.isZh ? "已安全回滚\(refHint)" : "Reverted with safety backup\(refHint)")
                self.refreshSelectedDiff()
            } else {
                showToast(out.message)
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

        let preSnapshot = book.sessions[key]
        if let preSnapshot {
            pushUndo(UndoEntry(
                snapshots: [preSnapshot],
                reviewedKeys: kind == .seen ? [key] : []
            ))
        }

        let now = nowMs()
        let ev = PulseEvent(
            tsMs: now,
            agent: item.record.agent,
            kind: kind,
            eventName: eventName,
            sessionID: item.record.sessionID,
            cwd: item.record.cwd
        )
        book.apply(ev)
        if kind == .seen, let newestReviewed = book.reviewedHistory.first, newestReviewed.key == key {
            persistReviewedTurnAsync(newestReviewed)
        }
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
        if !snapshots.isEmpty {
            pushUndo(UndoEntry(
                snapshots: snapshots,
                reviewedKeys: Set(snapshots.map(\.key))
            ))
        }

        let now = nowMs()
        var newlyReviewed: [ReviewedTurn] = []
        for item in readyItems {
            let ev = PulseEvent(
                tsMs: now,
                agent: item.record.agent,
                kind: .seen,
                eventName: "pulse.seen",
                sessionID: item.record.sessionID,
                cwd: item.record.cwd
            )
            book.apply(ev)
            if let top = book.reviewedHistory.first, top.key == item.record.key {
                newlyReviewed.append(top)
            }
            persistLocalEvent(ev)
        }
        for turn in newlyReviewed {
            persistReviewedTurnAsync(turn)
        }
        reproject(nowMs: now)
        saveSnapshotAsync()
        showToast(l10n.markedSeenToast, allowUndo: true)
    }

    package func archiveSession(_ key: SessionKey) {
        guard let item = projection.items.first(where: { $0.record.key == key }) else { return }
        if let preSnapshot = book.sessions[key] {
            pushUndo(UndoEntry(snapshots: [preSnapshot], reviewedKeys: []))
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
        queuedPrompts.removeValue(forKey: key)
        persistQueuedPromptsAsync()
        persistLocalEvent(ev)
        advanceSelectionAfterAction(actedOn: key)
        reproject(nowMs: now)
        saveSnapshotAsync()
        showToast(l10n.isZh ? "已归档会话" : "Session archived", allowUndo: true)
    }

    package func undoLastAction() {
        guard let entry = undoStack.popLast() else { return }
        book.restoreSessions(entry.snapshots, removingReviewedKeys: entry.reviewedKeys)
        let now = nowMs()
        for snap in entry.snapshots {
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
        if let db {
            let keys = entry.reviewedKeys
            ioQueue.async {
                for k in keys { db.deleteReviewedTurns(forKey: k) }
                let updated = (try? db.searchReviewedTurns(query: "", limit: 150)) ?? []
                Task { @MainActor [weak self] in
                    self?.historyTurns = updated
                }
            }
        }
        if let first = entry.snapshots.first {
            selectedReviewed = nil
            selectedKey = first.key
        }
        reproject(nowMs: now)
        saveSnapshotAsync()
        loadDiffForSelected()
        showToast(l10n.undoneToast, allowUndo: false)
    }

    package func restoreReviewedTurn(_ turn: ReviewedTurn) {
        book.restoreReviewedTurn(turn)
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
        if let db {
            let id = turn.id
            let query = historySearchQuery
            ioQueue.async {
                db.deleteReviewedTurn(id: id)
                let updated = (try? db.searchReviewedTurns(query: query, limit: 150)) ?? []
                Task { @MainActor [weak self] in
                    self?.historyTurns = updated
                }
            }
        }
        selectedReviewed = nil
        selectedKey = turn.key
        reproject(nowMs: now)
        saveSnapshotAsync()
        loadDiffForSelected()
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

        // Sync interactive approval configuration to HookInstaller if toggled.
        if next.interactiveApproval != previous.interactiveApproval
            || next.approvalTimeoutSec != previous.approvalTimeoutSec
        {
            installer.configureApproval(enabled: next.interactiveApproval, timeoutSec: next.approvalTimeoutSec)
            refreshConnections()
        }

        if next.terminalControlEnabled != previous.terminalControlEnabled {
            updateTerminalPeekLoop()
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
            "Interactive approval: \(settings.interactiveApproval), Terminal bridge: \(settings.terminalControlEnabled), Git writes: \(settings.gitWriteActionsEnabled)",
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
            let snap = (try? db.loadFullSnapshot()) ?? ([], 0, [:])
            let tail = (try? db.readAllEvents(afterSeq: snap.lastSeq)) ?? []
            let history = (try? db.searchReviewedTurns(query: "", limit: 150)) ?? []
            let queued = (try? db.loadQueuedPrompts()) ?? []
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.book.load(snap.sessions, subagentCallers: snap.subagentCallers, reviewedHistory: history)
                self.historyTurns = history
                self.queuedPrompts = Dictionary(uniqueKeysWithValues: queued.map { ($0.sessionKey, $0) })
                self.lastAppliedSeq = snap.lastSeq
                for ev in tail {
                    self.book.apply(ev)
                    self.lastAppliedSeq = max(self.lastAppliedSeq, ev.seq)
                }
                let now = self.nowMs()
                let promoted = self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                self.triggerDiffsForPromoted(promoted)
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
                var turnStarted: [(SessionKey, String)] = []
                var turnEnded: [(SessionKey, String, Int64, AgentID, String)] = []

                for ev in events where ev.seq > self.lastAppliedSeq {
                    let prevStatus = self.book.sessions[ev.sessionKey]?.status
                    self.book.apply(ev)
                    self.lastAppliedSeq = ev.seq

                    if let session = self.book.sessions[ev.sessionKey] {
                        if case .working = session.status, !(prevStatus?.isWorking ?? false), !session.cwd.isEmpty {
                            turnStarted.append((session.key, session.cwd))
                        }
                        if case .ready(let outcome) = session.status, !(prevStatus?.isReady ?? false) {
                            turnEnded.append((session.key, session.cwd, outcome.endedAtMs, session.agent, session.sessionID))
                        }
                        if !session.status.isWaiting {
                            self.pendingDecisions.removeValue(forKey: session.key)
                        }
                    }
                }

                let now = self.nowMs()
                let promoted = self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                self.saveSnapshotAsync()

                for (key, cwd) in turnStarted {
                    self.captureTurnBaseline(key: key, cwd: cwd)
                }
                for (key, cwd, endedMs, agent, sessionID) in turnEnded {
                    self.measureFinishedTurn(key: key, cwd: cwd, endedMs: endedMs, agent: agent, sessionID: sessionID)
                    self.dispatchQueuedPromptIfReady(for: key)
                }
                self.triggerDiffsForPromoted(promoted)
            }
        }
    }

    private func triggerDiffsForPromoted(_ keys: [SessionKey]) {
        for key in keys {
            guard let session = book.sessions[key], case .ready(let outcome) = session.status else { continue }
            measureFinishedTurn(
                key: key,
                cwd: session.cwd,
                endedMs: outcome.endedAtMs,
                agent: session.agent,
                sessionID: session.sessionID
            )
            dispatchQueuedPromptIfReady(for: key)
        }
    }

    private func captureTurnBaseline(key: SessionKey, cwd: String) {
        let now = nowMs()
        Task {
            if let baseline = await GitDiffEngine.captureBaseline(cwd: cwd, nowMs: now) {
                self.baselines[key] = baseline
                if let branch = baseline.branch {
                    self.book.attachDiffSummary(
                        DiffSummary(fileCount: 0, additions: 0, deletions: 0, commitState: .none),
                        branch: branch,
                        forKey: key
                    )
                }
            }
        }
    }

    private func measureFinishedTurn(key: SessionKey, cwd: String, endedMs: Int64, agent: AgentID, sessionID: String) {
        let turnTag = "\(key.description)#\(endedMs)"
        guard !measuredTurns.contains(turnTag) else { return }
        measuredTurns.insert(turnTag)

        let baseline = baselines[key]
        let sharedWith = projection.items.first(where: { $0.record.key == key })?.sharedFolderAgents ?? []
        let peerSessions = projection.items.compactMap { item -> GitDiffEngine.PeerWorktreeSession? in
            guard item.record.key != key, !item.record.cwd.isEmpty, item.record.cwd != cwd, !item.record.closed else {
                return nil
            }
            return GitDiffEngine.PeerWorktreeSession(agent: item.record.agent.shortName, cwd: item.record.cwd)
        }
        let allowEnrich = settings.transcriptEnrichment
        let dbRef = db

        Task {
            if allowEnrich && (agent == .claude || agent == .codex) {
                let enrichment = await Task.detached(priority: .utility) {
                    TranscriptEnricher.enrich(agent: agent, sessionID: sessionID, cwd: cwd)
                }.value
                if let enrichment {
                    self.book.applyEnrichment(
                        title: enrichment.title,
                        lastWords: enrichment.lastWords,
                        failedError: enrichment.failedError,
                        model: enrichment.model,
                        contextPercent: enrichment.contextPercent,
                        forKey: key,
                        nowMs: self.nowMs()
                    )
                    self.reproject(nowMs: self.nowMs())
                }
            }

            guard !cwd.isEmpty else { return }
            if let diff = await GitDiffEngine.measureTurn(
                cwd: cwd,
                baseline: baseline,
                sharedWith: sharedWith,
                peerSessions: peerSessions,
                nowMs: endedMs
            ) {
                self.book.attachDiffSummary(diff.summary, branch: diff.branch, forKey: key)
                self.reproject(nowMs: self.nowMs())
                self.saveSnapshotAsync()
                if let dbRef {
                    self.ioQueue.async {
                        try? dbRef.saveDiff(diff, forKey: key)
                    }
                }
                if self.selectedKey == key || self.selectedReviewed?.key == key {
                    self.selectedDiff = diff
                }
            }
        }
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
                for pid in deadPIDs {
                    self.book.markProcessExited(pid: pid)
                }
                let now = self.nowMs()
                let promoted = self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                self.triggerDiffsForPromoted(promoted)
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
        book.markProcessExited(pid: pid)
        let now = nowMs()
        let promoted = book.tick(nowMs: now)
        reproject(nowMs: now)
        triggerDiffsForPromoted(promoted)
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
                if probe.failedError != nil || probe.completedSummary != nil || probe.title != nil || probe.model != nil || probe.contextPercent != nil {
                    let wasWorking = current.status.isWorking
                    self.book.applyEnrichment(
                        title: probe.title,
                        lastWords: nil,
                        failedError: probe.failedError,
                        completedSummary: probe.completedSummary,
                        model: probe.model,
                        contextPercent: probe.contextPercent,
                        forKey: key,
                        nowMs: now
                    )
                    self.reproject(nowMs: now)
                    self.saveSnapshotAsync()
                    if wasWorking, let updated = self.book.sessions[key], case .ready(let outcome) = updated.status {
                        self.releaseTranscriptWatcher(for: key)
                        self.measureFinishedTurn(
                            key: key,
                            cwd: updated.cwd,
                            endedMs: outcome.endedAtMs,
                            agent: updated.agent,
                            sessionID: updated.sessionID
                        )
                        self.dispatchQueuedPromptIfReady(for: key)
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
        // Drop expired pending decisions cleanly.
        pendingDecisions = pendingDecisions.filter { $0.value.expiresAtMs > nowMs }

        let next = book.project(discoveredProcesses: discoveredProcesses, nowMs: nowMs)
        if next != projection {
            projection = next
            if selectedReviewed == nil {
                if let key = selectedKey, !next.items.contains(where: { $0.record.key == key }) {
                    selectedKey = next.items.first?.record.key
                    selectedDiff = nil
                    selectedDiffFile = nil
                    loadDiffForSelected()
                } else if selectedKey == nil {
                    selectedKey = next.items.first?.record.key
                    loadDiffForSelected()
                }
            }
        }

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
            pendingDecisions: pendingDecisions,
            nowMs: nowMs
        )
    }

    private func loadDiffForSelected() {
        if let rev = selectedReviewed {
            loadDiffForKey(rev.key)
            return
        }
        guard let item = selectedItem else {
            selectedDiff = nil
            loadingDiff = false
            return
        }
        loadDiffForKey(item.record.key)
    }

    private func loadDiffForKey(_ key: SessionKey) {
        guard let db else { return }
        loadingDiff = true
        ioQueue.async {
            let loaded = try? db.loadDiff(forKey: key)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let stillSelected = (self.selectedReviewed?.key == key) || (self.selectedItem?.record.key == key)
                guard stillSelected else { return }
                self.selectedDiff = loaded
                self.loadingDiff = false
            }
        }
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
                let promoted = self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                self.triggerDiffsForPromoted(promoted)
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
        case .approveDecision(let decisionID):
            respondToDecision(id: decisionID, allow: true)
        case .denyDecision(let decisionID):
            respondToDecision(id: decisionID, allow: false)
        case .dismissWait, .markSeen:
            if let key { dismissOrMarkSeen(key) }
        case .markAllSeen:
            markAllSeen()
        case .openOrJump:
            if let key, let item = projection.items.first(where: { $0.record.key == key }) {
                if item.record.status.isWaiting && pendingDecisions[key] == nil && item.landingPlan.precision == .exact {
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

    private func persistLocalEvent(_ ev: PulseEvent) {
        guard let db else { return }
        ioQueue.async { [weak self] in
            guard let seq = try? db.appendEvent(ev) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastAppliedSeq = max(self.lastAppliedSeq, seq)
            }
        }
    }

    private func persistReviewedTurnAsync(_ turn: ReviewedTurn) {
        guard let db else { return }
        let query = historySearchQuery
        ioQueue.async {
            try? db.saveReviewedTurn(turn)
            let updated = (try? db.searchReviewedTurns(query: query, limit: 150)) ?? []
            Task { @MainActor [weak self] in
                self?.historyTurns = updated
            }
        }
    }

    private func persistQueuedPromptsAsync() {
        guard let db else { return }
        let list = Array(queuedPrompts.values)
        ioQueue.async {
            try? db.saveQueuedPrompts(list)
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
