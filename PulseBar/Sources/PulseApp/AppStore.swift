import AppKit
import Foundation
import Observation
import PulseKit

package enum DetailTab: String, CaseIterable, Sendable {
    case summary
    case diff
}

/// Single unidirectional `@MainActor @Observable` store for the entire Pulse application.
/// All SQLite I/O, process scanning, Git diffing, transcript enrichment, and hook installation run off-main.
@MainActor
@Observable
package final class AppStore {
    // MARK: - Published UI State

    package private(set) var projection: InboxProjection = .empty
    package var selectedKey: SessionKey?
    package var isExpanded: Bool = false
    package var isPinned: Bool = false
    package var activeTab: DetailTab = .summary
    package private(set) var selectedDiff: TurnDiff?
    package private(set) var loadingDiff: Bool = false
    package var quietExpanded: Bool = false
    package private(set) var connections: [AgentConnection] = []
    package private(set) var isInstallingHooks: Bool = false
    package private(set) var connectionTestResult: String?
    package private(set) var settings: PulseSettings = PulseSettings()
    package private(set) var loginItemStatus: LoginItemStatus = .disabled
    package private(set) var notificationAuth: NotificationAuthState = .unknown
    package private(set) var shortcutConflict: Bool = false
    package private(set) var toastMessage: String?
    package private(set) var rowNotice: (key: SessionKey, text: String)?
    package var panelOpen: Bool = false

    // MARK: - Callbacks Wired by AppDelegate

    package var onTogglePanel: (() -> Void)?
    package var onOpenPanel: ((_ selectKey: SessionKey?, _ expand: Bool) -> Void)?
    package var onClosePanel: (() -> Void)?
    package var onOpenSettings: ((_ tab: Int?) -> Void)?

    // MARK: - Core Services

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
    private var baselines: [SessionKey: GitBaseline] = [:]
    private var measuredTurns: Set<String> = []
    private var planner = NotificationPlanner()
    private var tickTask: Task<Void, Never>?
    private var processScanTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var displayAsleep = false

    package init(directory: URL = SQLiteStore.defaultDirectory()) {
        self.directory = directory
        self.wakeSocket = WakeSocketServer(directory: directory)
        self.installer = HookInstaller(pulseDirectory: directory)
        self.settings = Self.loadSettings(from: directory)
        self.isPinned = settings.panelPinned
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

        // Seed launcher and inspect agent connections off-main.
        ioQueue.async { [installer, db] in
            installer.seedLauncher()
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                self?.connections = conns
            }
        }

        // Load materialized snapshot + replay tail events cleanly before first projection.
        bootstrapFromStore()

        // Start AF_UNIX SOCK_DGRAM wakeup listener (sub-ms response to live hooks).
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
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        wakeSocket.stop()
        shortcut.unregister()
        // Persist final snapshot cleanly on quit.
        let sessions = book.allSessions
        let seq = lastAppliedSeq
        if let db {
            try? db.saveSnapshot(sessions: sessions, lastSeq: seq)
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

    // MARK: - Selected Item Helpers

    package var selectedItem: InboxItem? {
        if let selectedKey, let match = projection.items.first(where: { $0.record.key == selectedKey }) {
            return match
        }
        return projection.items.first
    }

    package var visibleItems: [InboxItem] {
        let active = projection.activeItems
        if active.isEmpty || quietExpanded {
            return projection.items
        }
        return active
    }

    package func select(_ key: SessionKey?, expand: Bool? = nil) {
        selectedKey = key
        if let expand { isExpanded = expand }
        loadDiffForSelected()
    }

    package func toggleExpanded() {
        isExpanded.toggle()
        if isExpanded && selectedKey == nil {
            selectedKey = visibleItems.first?.record.key
        }
        loadDiffForSelected()
    }

    package func togglePinned() {
        isPinned.toggle()
        updateSetting { $0.panelPinned = isPinned }
    }

    // MARK: - User Actions

    package func jumpToSession(_ item: InboxItem) {
        let key = item.record.key
        let plan = item.landingPlan
        let isReady = item.record.status.isReady

        Task {
            let outcome = await terminalFocus.land(plan: plan)
            switch outcome {
            case .copiedAttach:
                showToast(l10n.copiedAttachToast)
            case .exact:
                if isReady { markSeen(key) }
                if !isPinned { onClosePanel?() }
            case .window:
                if isReady { markSeen(key) }
                showRowNotice(key: key, text: l10n.isZh ? "已打开项目窗口——终端面板需手动点开" : "Opened project window — click the terminal panel")
                if !isPinned { onClosePanel?() }
            case .appOnly(let triedAutomation):
                if isReady { markSeen(key) }
                let msg = triedAutomation
                    ? (l10n.isZh ? "已打开应用——可在系统设置「自动化」允许 Pulse 定位标签" : "Opened app — allow Automation in System Settings for tab focus")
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
        if item.record.status.isWaiting {
            kind = .dismiss
            eventName = "pulse.dismiss"
        } else if item.record.status.isReady {
            kind = .seen
            eventName = "pulse.seen"
        } else {
            return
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
        persistEventAsync(ev)
        advanceSelectionAfterAction(actedOn: key)
        reproject(nowMs: now)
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
        let now = nowMs()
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
            persistEventAsync(ev)
        }
        reproject(nowMs: now)
    }

    package func copySelectedText() {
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

    // MARK: - Keyboard Navigation (Pure & Predictable)

    package func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if keyCode == 53 { // Esc
            if isExpanded {
                isExpanded = false
            } else {
                onClosePanel?()
            }
            return true
        }
        if flags == .command && chars == "w" {
            onClosePanel?()
            return true
        }
        if flags == .command && chars == "," {
            onClosePanel?()
            onOpenSettings?(nil)
            return true
        }
        if flags == .command && chars == "p" {
            togglePinned()
            return true
        }
        if flags == .command && chars == "r" {
            refreshAll()
            return true
        }
        if flags == .command && (chars == "d" || keyCode == 51) { // ⌘D or ⌘⌫
            if let key = selectedItem?.record.key {
                dismissOrMarkSeen(key)
            }
            return true
        }
        if flags == .command && chars == "y" {
            if !isExpanded { isExpanded = true }
            activeTab = .diff
            loadDiffForSelected()
            return true
        }
        if flags == .command && chars == "c" {
            // Only intercept ⌘C if user does not have an active text selection inside NSTextView.
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
                return false
            }
            copySelectedText()
            return true
        }
        if flags.isEmpty {
            switch keyCode {
            case 126: // Up arrow
                moveSelection(delta: -1)
                return true
            case 125: // Down arrow
                moveSelection(delta: 1)
                return true
            case 124: // Right arrow -> expand split-view
                if !isExpanded {
                    isExpanded = true
                    loadDiffForSelected()
                } else if activeTab == .summary && (selectedDiff?.summary.hasChanges ?? false) {
                    activeTab = .diff
                }
                return true
            case 123: // Left arrow -> switch back to summary or collapse
                if isExpanded && activeTab == .diff {
                    activeTab = .summary
                } else if isExpanded {
                    isExpanded = false
                }
                return true
            case 49: // Space -> toggle split-view review
                toggleExpanded()
                return true
            case 36, 76: // Return / Enter -> jump to terminal
                if let item = selectedItem {
                    jumpToSession(item)
                }
                return true
            default:
                break
            }
        }
        return false
    }

    // MARK: - Settings & Hook Management

    package func updateSetting(_ mutate: (inout PulseSettings) -> Void) {
        var next = settings
        mutate(&next)
        guard next != settings else { return }
        settings = next
        Self.saveSettings(next, to: directory)
        applyShortcut()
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
            "Agents:",
        ]
        for conn in connections where conn.presentOnMac || conn.state != .notInstalled {
            lines.append("  - \(conn.agent.rawValue): \(conn.state)\(conn.caveat.map { " (\($0))" } ?? "")")
        }
        lines.append("Sessions (\(projection.items.count)):")
        for item in projection.items {
            lines.append("  - \(item.record.agent.rawValue) [\(item.record.key.shortDigest)] \(item.record.status.priority) landing=\(item.landingPlan.precision.rawValue)")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        showToast(l10n.copiedToast)
    }

    // MARK: - Private Pipeline

    private func bootstrapFromStore() {
        guard let db else { return }
        ioQueue.async { [weak self] in
            let snap = (try? db.loadSnapshot()) ?? ([], 0)
            let tail = (try? db.readEvents(afterSeq: snap.lastSeq)) ?? []
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.book.load(snap.sessions)
                self.lastAppliedSeq = snap.lastSeq
                for ev in tail {
                    self.book.apply(ev)
                    self.lastAppliedSeq = max(self.lastAppliedSeq, ev.seq)
                }
                let now = self.nowMs()
                self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                self.scanProcesses()
            }
        }
    }

    private func ingestNewEvents() {
        guard let db else { return }
        let after = lastAppliedSeq
        ioQueue.async { [weak self] in
            guard let events = try? db.readEvents(afterSeq: after), !events.isEmpty else { return }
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
                    }
                }

                let now = self.nowMs()
                self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                self.saveSnapshotAsync()

                for (key, cwd) in turnStarted {
                    self.captureTurnBaseline(key: key, cwd: cwd)
                }
                for (key, cwd, endedMs, agent, sessionID) in turnEnded {
                    self.measureFinishedTurn(key: key, cwd: cwd, endedMs: endedMs, agent: agent, sessionID: sessionID)
                }
            }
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
        let allowEnrich = settings.transcriptEnrichment
        let dbRef = db

        Task {
            // 1. Optional read-only local transcript enrichment if title or summary missing.
            if allowEnrich && (agent == .claude || agent == .codex) {
                let enrichment = await Task.detached(priority: .utility) {
                    TranscriptEnricher.enrich(agent: agent, sessionID: sessionID, cwd: cwd)
                }.value
                if let enrichment {
                    self.book.applyEnrichment(
                        title: enrichment.title,
                        lastWords: enrichment.lastWords,
                        failedError: enrichment.failedError,
                        forKey: key,
                        nowMs: self.nowMs()
                    )
                    self.reproject(nowMs: self.nowMs())
                }
            }

            // 2. Measure exact turn changes via Turn-Start Git Baseline (2-3 fast git calls).
            guard !cwd.isEmpty else { return }
            if let diff = await GitDiffEngine.measureTurn(cwd: cwd, baseline: baseline, sharedWith: sharedWith, nowMs: endedMs) {
                self.book.attachDiffSummary(diff.summary, branch: diff.branch, forKey: key)
                self.reproject(nowMs: self.nowMs())
                self.saveSnapshotAsync()
                if let dbRef {
                    self.ioQueue.async {
                        try? dbRef.saveDiff(diff, forKey: key)
                    }
                }
                if self.selectedKey == key {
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
                self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
            }
        }
    }

    private func refreshConnections() {
        ioQueue.async { [installer, db] in
            let diag = db?.diagnostics() ?? StoreDiagnostics()
            let conns = installer.inspectAll(diagnostics: diag)
            Task { @MainActor [weak self] in
                self?.connections = conns
            }
        }
    }

    private func reproject(nowMs: Int64) {
        let next = book.project(discoveredProcesses: discoveredProcesses, nowMs: nowMs)
        if next != projection {
            projection = next
            // Keep selectedKey valid if the selected item disappeared.
            if let key = selectedKey, !next.items.contains(where: { $0.record.key == key }) {
                selectedKey = next.items.first?.record.key
                loadDiffForSelected()
            } else if selectedKey == nil {
                selectedKey = next.items.first?.record.key
                loadDiffForSelected()
            }
        }

        // Plan notifications (frontmost suppression + quiet catch-up + auto-withdrawal).
        let frontKey = frontmostMatchingSessionKey(in: next)
        let (toPost, withdraw) = planner.plan(
            projection: next,
            settings: settings,
            frontmostSessionKey: frontKey,
            panelOpen: panelOpen,
            nowMs: nowMs
        )
        notifications.deliver(toPost, withdrawIDs: withdraw, nowMs: nowMs)
    }

    private func loadDiffForSelected() {
        guard let item = selectedItem else {
            selectedDiff = nil
            loadingDiff = false
            return
        }
        let key = item.record.key
        guard let db else { return }
        loadingDiff = true
        ioQueue.async {
            let loaded = try? db.loadDiff(forKey: key)
            Task { @MainActor [weak self] in
                guard let self, self.selectedItem?.record.key == key else { return }
                self.selectedDiff = loaded
                self.loadingDiff = false
            }
        }
    }

    private func frontmostMatchingSessionKey(in proj: InboxProjection) -> SessionKey? {
        guard let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        // Only treat the user as "looking right at it" if exactly ONE live session lives in that frontmost app.
        let matching = proj.items.filter { $0.record.landing.hostBundleID == frontBundle && !$0.record.closed }
        return matching.count == 1 ? matching[0].record.key : nil
    }

    private func startBackgroundLoops() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                let baseSec: UInt64 = self.panelOpen ? 5 : 30
                let sleepSec = lowPower ? baseSec * 2 : baseSec
                try? await Task.sleep(for: .seconds(sleepSec))
                guard !Task.isCancelled, !self.displayAsleep else { continue }
                let now = self.nowMs()
                self.book.tick(nowMs: now)
                self.reproject(nowMs: now)
                if let db = self.db {
                    self.ioQueue.async { db.prune(nowMs: now) }
                }
            }
        }

        processScanTask = Task { [weak self] in
            var intervalSec: UInt64 = 20
            while !Task.isCancelled {
                guard let self else { break }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                try? await Task.sleep(for: .seconds(lowPower ? intervalSec * 2 : intervalSec))
                guard !Task.isCancelled, !self.displayAsleep else { continue }
                let prevCount = self.discoveredProcesses.count
                self.scanProcesses()
                intervalSec = (self.discoveredProcesses.count == prevCount)
                    ? min(180, intervalSec * 2)
                    : 20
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
        case .openOrJump:
            if let key, let item = projection.items.first(where: { $0.record.key == key }) {
                if item.record.status.isWaiting && item.landingPlan.precision == .exact {
                    jumpToSession(item)
                } else {
                    onOpenPanel?(key, true)
                }
            } else {
                onOpenPanel?(nil, false)
            }
        }
    }

    private func applyShortcut() {
        shortcut.configure(enabled: settings.shortcutEnabled, preset: settings.shortcut) { [weak self] in
            self?.onTogglePanel?()
        }
        shortcutConflict = shortcut.registrationFailed
    }

    private func showToast(_ text: String) {
        toastMessage = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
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

    private func persistEventAsync(_ ev: PulseEvent) {
        guard let db else { return }
        ioQueue.async {
            _ = try? db.appendEvent(ev)
        }
    }

    private func saveSnapshotAsync() {
        guard let db else { return }
        let sessions = book.allSessions
        let seq = lastAppliedSeq
        ioQueue.async {
            try? db.saveSnapshot(sessions: sessions, lastSeq: seq)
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
