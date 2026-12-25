import Foundation
import AppKit
import Observation

/// The model every view reads: UI-facing state and the intents a view may
/// send. Nothing else — the decisions are the pure models'.
///
/// Three classes share the app's state:
///
/// - `ScanEngine` (not observed) owns the session book, the watchers, the
///   process scan and the tick. It hands each projection to
///   `land(_:nowMs:baseline:)`.
/// - `WaitNotifier` (not observed) owns the banners — "needs you" and
///   results: planning, posting, rate limiting (its in-memory `WaitLedger`
///   and `ResultLedger`) and clicks.
/// - `StatusStore` (this, `@Observable`) holds the snapshot and rows, the
///   settings and a handful of UI flags. A view is invalidated only by the
///   properties its body read, and Observation announces every assignment,
///   equal or not — so every write on the scan path is guarded
///   (`land(_:_:)`): a property is assigned only when its value changed.
///   `ScanQuietTests` tracks every observed property here and holds it to
///   that.
@MainActor
@Observable
final class StatusStore {
    // MARK: Observed — what views draw

    /// The glance: the lamp, the menu-bar title, the counts.
    var snapshot = PulseSnapshot()
    /// Every row the last projection produced, in its order — state only;
    /// what a session said lately is read from the book when a row is drawn
    /// (`facts(for:)`).
    var rows: [AgentRow] = []
    /// The person's settings, persisted as `settings.json`. Change them
    /// through `set(_:_:)` so the change is saved and applied.
    var settings = PulseSettings()
    var hooksStatus: HooksSupport.Status = .unknown
    /// How each agent's config carries Pulse's hook (`HooksSupport.inspect`)
    /// — read at launch, when Settings opens and after an install; never on
    /// the scan path.
    var hookInstalls: [AgentID: Connection.Install] = [:]
    /// What else each agent's config says — a vendor setting that silences
    /// hooks, when the file Pulse edits last changed (`HooksSupport.config`)
    /// — read with `hookInstalls`.
    var hookConfigs: [AgentID: Connection.Config] = [:]
    /// A `probeHooks` read is under way.
    @ObservationIgnored private var probing = false
    /// Agents whose vendor folder is on this Mac (`HooksInstaller.vendorPresent`)
    /// — read at launch and when the tray opens; never on the scan path.
    var presentAgents: Set<AgentID> = []
    /// Agents on this Mac (a vendor folder, or a live process) whose movable
    /// config folder Pulse installs into is missing
    /// (`Connection.configDirMissing`) — read with `presentAgents`.
    var configDirMissing: Set<AgentID> = []
    /// The agents the setup card just connected: the card shows what is
    /// left to do until "Got it". nil otherwise; not saved.
    var setupConnected: Set<AgentID>?
    /// Pulse's login item as macOS reports it (`SMAppService`); nil until
    /// read. The Settings toggle shows this, not what was asked.
    var loginItem: LoginItemState?
    /// Notification authorization — a denied prompt used to fail silently.
    var notifyAuthorized: Bool?
    /// Notification Center refused the last "needs you" banner.
    var waitingBannerFailed = false
    /// What happened the last time the user pressed a button on this row —
    /// a click that reached nothing says so, briefly (and, once, what would
    /// make it land exactly).
    var rowActionNotices: [SessionKey: RowNotice] = [:]
    /// The page Settings shows when it opens from a deep link.
    private(set) var settingsFocus = SettingsFocus()
    /// The global shortcut as macOS answered: registered, refused (another
    /// app holds the chord), or nil — off, or not started.
    var shortcutRegistered: Bool?
    /// Settings' "Test connection", its last answer; nil not run.
    var hookPing: HookPing.Result?
    /// What macOS says about Apple Events to each terminal (bundle id →
    /// state) — read when Settings opens, never on the scan path.
    var automation: [String: AutomationState] = [:]

    /// What Git says each finished turn changed (`ChangeWatcher`): read once
    /// as the turn ends, kept while its result is listed.
    var changes: [SessionKey: TurnChanges] = [:]
    /// Turns going on in one folder: each with the agents beside it.
    var together: [SessionKey: [AgentID]] = [:]

    // MARK: Not observed

    /// One-shot tray selection seed: a banner or shortcut opens the tray on
    /// this row. No view draws it directly.
    @ObservationIgnored private(set) var pendingReveal: SessionKey?
    /// A QA fixture's rows are on screen (`PulseQA`): no live scan, login
    /// item or version check replaces them before the capture.
    @ObservationIgnored var previewFixtureActive = false
    /// A QA fixture's session facts, in place of the book's.
    @ObservationIgnored var fixtureFacts: [SessionKey: SessionFacts] = [:]
    /// Last value handed to `SMAppService` — a settings write that did not
    /// change it does not register again.
    @ObservationIgnored private var appliedLaunchAtLogin: Bool?
    /// Opens the tray. Tests replace it to see a reopen arrive; the app's
    /// is the status item's popover.
    @ObservationIgnored var showTray: @MainActor () -> Void = { TrayReveal.show() }
    /// Settings are saved and applied (the login item) only once `start()`
    /// has read them, so a store a test or a fixture builds never touches
    /// the developer's own file or login items.
    @ObservationIgnored private var started = false
    /// Fires once when quiet mode's snooze runs out, so the waits queued
    /// during quiet are delivered then — not at the next minute tick.
    @ObservationIgnored private var quietEndTask: Task<Void, Never>?

    let engine: ScanEngine
    let notifier: WaitNotifier
    let socket: SocketBridge
    let changeWatcher: ChangeWatcher
    /// The interface's language: the system's (`ResolvedLanguage.system`),
    /// read once. A test passes one.
    let lang: ResolvedLanguage

    init(lang: ResolvedLanguage = .system, socketPath: String = PulseSocket.path()) {
        self.lang = lang
        engine = ScanEngine()
        notifier = WaitNotifier()
        socket = SocketBridge(socketPath: socketPath)
        changeWatcher = ChangeWatcher()
        engine.model = self
        changeWatcher.model = self
        notifier.model = self
        socket.model = self
    }

    func tr(_ key: L10n.Key) -> String { L10n.t(key, lang) }

    /// Assign an observed property only when the value changed: an equal
    /// assignment would still wake every view that reads it.
    func land<Value: Equatable>(_ path: ReferenceWritableKeyPath<StatusStore, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    // MARK: - Lifecycle

    func start() {
        DebugLog.write("start begin \(PulseVersion.fingerprint)")
        HooksSupport.seedAssets()
        probeHooks()
        refreshPresentAgents()
        if let loaded = PulseSettings.loadIfPresent() {
            land(\.settings, loaded)
            DebugLog.write("settings \(loaded.debugDescription)")
        }
        started = true
        // macOS already holds the login item; `refreshLoginItem` reads it.
        appliedLaunchAtLogin = settings.launchAtLogin
        refreshLoginItem()
        notifier.start()
        GlobalShortcut.shared.onPress = { [weak self] in self?.shortcutPressed() }
        applyShortcut()
        socket.start()
        engine.start()
        scheduleQuietEnd()
        DebugLog.write("start armed")
    }

    func quit() {
        socket.stop()
        engine.stop()
        NSApp?.terminate(nil)
    }

    /// One projection. Each observed property is assigned only when its
    /// value changed; a projection that finds the same world announces
    /// nothing — it carries state only, so plain equality says so.
    /// `baseline`: the event log has not been read yet (or this is the
    /// projection of its first read) — a wait already there is not a new
    /// one.
    func land(_ state: TrayState, nowMs: Int64, baseline: Bool = false) {
        land(\.rows, state.rows)
        changeWatcher.landed(nowMs: nowMs)
        notifier.scanLanded(state, nowMs: nowMs, baseline: baseline)
        land(\.snapshot, state.snapshot)
    }

    // MARK: - The shortcut, quiet mode, the connection test

    /// Register the chord when the setting is on; drop it when off.
    func applyShortcut() {
        guard started else { return }
        let on = settings.globalShortcut
        let registered = GlobalShortcut.shared.set(enabled: on, choice: settings.shortcut)
        land(\.shortcutRegistered, on ? registered : nil)
    }

    func setGlobalShortcut(_ on: Bool) {
        set(\.globalShortcut, on)
        applyShortcut()
    }

    /// The chord: the tray on the oldest wait, else on the newest result —
    /// the list's first row — or closed when it is open.
    func shortcutPressed() {
        if let tray = StatusItemController.shared, tray.isTrayShown {
            tray.close()
        } else {
            requestTrayReveal(key: rows.first { $0.isBlocked || $0.isYourTurn }?.key)
        }
    }

    /// Jump straight to the oldest blocked terminal (menu bar right-click).
    func jumpToOldestWait() {
        guard let target = rows.first(where: \.isBlocked) else {
            requestTrayReveal()
            return
        }
        focusTerminal(target)
    }

    func setShortcut(_ choice: ShortcutChoice) {
        set(\.shortcut, choice)
        applyShortcut()
    }

    /// Temporarily snooze all notification banners for `minutes` (lamp stays red).
    func setQuiet(minutes: Int, nowMs: Int64 = ScanEngine.nowMs()) {
        let until = nowMs + Int64(max(1, minutes)) * 60 * 1000
        set(\.quietUntilMs, until)
        engine.project(nowMs: nowMs)
        scheduleQuietEnd(nowMs: nowMs)
    }

    /// Arm the one-shot that ends quiet mode at its deadline (or cancel it
    /// when quiet is off). The deadline is a moment, not a tick: when it
    /// passes, one projection clears the snooze and the queued waits that
    /// are still open go out at once.
    private func scheduleQuietEnd(nowMs: Int64 = ScanEngine.nowMs()) {
        quietEndTask?.cancel()
        quietEndTask = nil
        let until = settings.quietUntilMs
        guard until > 0 else { return }
        let delayMs = Self.quietEndDelayMs(until: until, nowMs: nowMs)
        quietEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.quietEndTask = nil
            guard self.settings.quietUntilMs == until else { return }
            let now = ScanEngine.nowMs()
            // A deadline past the longest wait: sleep again toward it.
            guard !self.settings.isQuiet(at: now) else {
                self.scheduleQuietEnd(nowMs: now)
                return
            }
            DebugLog.write("quiet ended queued=\(self.notifier.ledger.queuedKeys.count)")
            self.engine.project()
            self.notifier.deliverPendingIfPossible()
        }
    }

    /// How long the quiet-end task sleeps: until the deadline (and a beat
    /// past it), but never more than a day at once — a deadline a hand-edited
    /// `settings.json` put centuries away re-arms daily instead of
    /// overflowing. Pure.
    nonisolated static func quietEndDelayMs(until: Int64, nowMs: Int64) -> Int64 {
        let day: Int64 = 86_400_000
        let remaining = until > nowMs ? until - nowMs : 0
        return min(remaining, day) + 250
    }

    /// Resume notification banners immediately and deliver any still-open waits queued during quiet mode.
    func resumeQuiet() {
        guard settings.quietUntilMs != 0 else { return }
        set(\.quietUntilMs, 0)
        quietEndTask?.cancel()
        quietEndTask = nil
        engine.project()
        notifier.deliverPendingIfPossible()
    }

    /// Remaining quiet duration label at `date`, or nil when not snoozed.
    func quietRemaining(at date: Date = Date()) -> String? {
        settings.quietRemaining(at: Self.ms(date), lang: lang)
    }

    /// Every result in the tray, looked at: the same `pulse.seen` a click on
    /// each would write.
    func markAllSeen() {
        for row in rows where row.isYourTurn { markTurnSeen(row) }
    }

    /// Ask macOS, without prompting, what it allows for each terminal.
    func refreshAutomation() {
        Task { @MainActor [weak self] in
            let states = await Task.detached(priority: .utility) { AutomationCheck.all() }.value
            self?.land(\.automation, states)
        }
    }


    /// Run the installed launcher with `--ping` off the main thread and
    /// read whether a Pulse answered after the click (`HookPing`).
    func testHookConnection() {
        guard hookPing != .running else { return }
        let launcher = HooksInstaller.launcherURL.path
        guard FileManager.default.isExecutableFile(atPath: launcher) else {
            land(\.hookPing, .noLauncher)
            return
        }
        land(\.hookPing, .running)
        let since = Self.ms(Date()) - 1_000
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                ConnectionTest.run(launcher: launcher, since: since)
            }.value
            self?.land(\.hookPing, result)
            DebugLog.write("hook ping \(result)")
        }
    }

    /// What a session said lately — its steps, last words, error and
    /// clocks — read from the book when a row is drawn.
    func facts(for key: SessionKey) -> SessionFacts {
        previewFixtureActive ? fixtureFacts[key] ?? .empty : engine.book.facts(for: key)
    }

    /// What the agents' configs carry now: the status line and each
    /// agent's install.
    /// Read off the main thread: a config on a slow or network volume
    /// never holds a click. A failure the last run reported stays.
    func probeHooks() {
        if hooksStatus == .unknown { land(\.hooksStatus, .ready()) }
        guard !probing else { return }
        probing = true
        Task { [weak self] in
            let (installs, configs) = await Task.detached(priority: .userInitiated) {
                (HooksSupport.inspectAll(), HooksSupport.configAll())
            }.value
            guard let self else { return }
            self.probing = false
            self.land(\.hookInstalls, installs)
            self.land(\.hookConfigs, configs)
        }
    }

    /// Every agent's connection: its install (the last failure wins), the
    /// vendor event heard last and the last one not used, and why a whole
    /// install may say nothing — the engine's and the last probe's, so a
    /// redraw reads no file.
    var connections: [Connection] {
        let failures = hooksStatus.failures
        return AgentID.priority.map { agent in
            Connection.make(
                agent: agent,
                probed: hookInstalls[agent],
                failure: failures[agent],
                heard: engine.latestHeard[agent],
                ignored: engine.latestIgnored[agent],
                configDirMissing: configDirMissing.contains(agent),
                config: hookConfigs[agent] ?? Connection.Config(),
                logWhole: engine.logWhole
            )
        }
    }

    /// Which agents are on this Mac: one directory check per agent — and, for an
    /// agent whose config folder can be moved, whether the default one
    /// Pulse installs into is there.
    func refreshPresentAgents() {
        let present = Set(AgentID.priority.filter(HooksInstaller.vendorPresent))
        land(\.presentAgents, present)
        let running = Set(engine.processes.map(\.agent))
        land(\.configDirMissing, Set(AgentID.priority.filter { agent in
            Connection.configDirMissing(
                agent: agent,
                present: present.contains(agent) || running.contains(agent),
                exists: HooksInstaller.homeFolderExists
            )
        }))
    }

    // MARK: - Settings

    /// Change one setting, save it, and apply what it affects outside the
    /// file — the login item. Everything else is read where it is used.
    func set<Value: Equatable>(_ keyPath: WritableKeyPath<PulseSettings, Value>, _ value: Value) {
        guard settings[keyPath: keyPath] != value else { return }
        settings[keyPath: keyPath] = value
        guard started else { return }
        settings.save()
        applyLaunchAtLogin()
    }

    private func applyLaunchAtLogin() {
        guard appliedLaunchAtLogin != settings.launchAtLogin else { return }
        appliedLaunchAtLogin = settings.launchAtLogin
        let enabled = settings.launchAtLogin
        // `[self]`: the outer closure holds the store for the moment the
        // call takes (as it always did); the main-actor hop holds it weakly.
        DispatchQueue.global(qos: .utility).async { [self] in
            let state = LoginItem.setEnabled(enabled)
            Task { @MainActor [weak self] in
                self?.land(\.loginItem, state)
            }
        }
    }

    /// The login toggle. It shows what macOS says, so it can read off while
    /// the setting is on (macOS did not take it, or the person removed Pulse
    /// in System Settings): the same answer asks macOS again rather than
    /// doing nothing.
    func setLaunchAtLogin(_ on: Bool) {
        if started, settings.launchAtLogin == on, let state = loginItem, state.isOn != on {
            appliedLaunchAtLogin = nil
            applyLaunchAtLogin()
            return
        }
        set(\.launchAtLogin, on)
    }

    /// Read the login item — at launch, Settings opening, the app coming
    /// forward: the person may have changed it in System Settings. macOS is
    /// the truth; the setting follows it, quietly: saved, nothing applied.
    func refreshLoginItem() {
        guard started, !previewFixtureActive else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            let state = LoginItem.state
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.land(\.loginItem, state)
                self.appliedLaunchAtLogin = state.isOn
                guard self.settings.launchAtLogin != state.isOn else { return }
                self.settings.launchAtLogin = state.isOn
                self.settings.save()
            }
        }
    }

    /// Open Settings, optionally on a page — the agents' connections or
    /// notifications.
    func openSettings(focus target: SettingsFocus.Target? = nil) {
        var next = settingsFocus
        next.target = target
        if target != nil { next.token &+= 1 }
        land(\.settingsFocus, next)
        SettingsWindowController.shared.show(store: self)
    }

    // MARK: - The tray

    func trayWillAppear() {
        if !previewFixtureActive { refreshPresentAgents() }
    }

    /// The tray came on screen — tick faster while the person reads it.
    func trayDidAppear() {
        engine.setTrayOpen(true)
        if !previewFixtureActive { engine.refresh(reason: "trayOpen") }
    }

    func trayDidDisappear() {
        engine.setTrayOpen(false)
    }

    /// Open the tray — optionally selecting a row once it is on screen.
    func requestTrayReveal(key: SessionKey? = nil) {
        pendingReveal = key
        showTray()
    }

    /// The pending reveal, once: the tray takes it and it is gone.
    func takePendingReveal() -> SessionKey? {
        defer { pendingReveal = nil }
        return pendingReveal
    }

    /// The tray row's face as a pure value at `date`.
    func trayRowModel(
        _ row: AgentRow,
        at date: Date = Date(),
        showBranch: Bool = false,
        expanded: Bool = false,
        wordsOpen: Bool = false
    ) -> TrayRowModel {
        TrayRowModel.make(TrayRowModel.Input(
            row: row,
            facts: facts(for: row.key),
            changes: changes[row.key],
            together: together[row.key] ?? [],
            actionNotice: rowActionNotices[row.key],
            showBranch: showBranch,
            expanded: expanded,
            wordsOpen: wordsOpen,
            lang: lang,
            nowMs: Self.ms(date)
        ))
    }

    /// Copy what the row says — a wait's ask, a result's last words.
    func copyWords(_ row: AgentRow) {
        let said = facts(for: row.key)
        let text = row.wait?.ask ?? (row.isFailedTurn && !said.lastError.isEmpty ? said.lastError : said.lastWords)
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(words, forType: .string)
        DebugLog.write("words copied")
    }

    /// The window with what this result changed. Opening it is not having
    /// looked at the result: the card stays, with the way to its terminal.
    func showChanges(_ row: AgentRow) {
        let since = facts(for: row.key).turnStartMs
        guard TrayRowModel.canShowChanges(row: row, facts: facts(for: row.key), changes: changes[row.key]) else { return }
        let face = trayRowModel(row)
        ChangesWindowController.shared.show(
            ChangesModel(lang: lang, title: face.title, place: face.place, changes: changes[row.key]),
            cwd: row.cwd, sinceMs: since
        )
        DebugLog.write("changes opened")
    }

    /// The command that attaches a terminal to a background session, on the
    /// pasteboard. Pulse opens no terminal and types nothing; the result
    /// stays until the person has been there.
    func copyAttach(_ row: AgentRow) {
        guard row.isBackground else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(row.attachCommand, forType: .string)
        noteRowAction(row.key, RowNotice(text: tr(.attachCopied), confirms: true))
        DebugLog.write("attach command copied")
    }

    /// The agents whose config carries Pulse's hook, as last read.
    var hookedAgents: Set<AgentID> {
        Set(hookInstalls.filter { $0.value.carriesHook }.keys)
    }

    private static func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

    /// The tray header: what matters most, in words.
    var trayHeaderModel: TrayHeaderModel {
        TrayHeaderModel.make(counts: snapshot.counts, lang: lang)
    }

    /// What the tray's one notice is chosen from.
    var trayNoticeInput: TrayNoticeModel.Input {
        let connections = self.connections
        return TrayNoticeModel.Input(
            lang: lang,
            notifyAuthorized: notifyAuthorized,
            bannerFailed: waitingBannerFailed && rows.contains(where: \.isBlocked),
            unconnected: TrayNoticeModel.unconnected(
                present: presentAgents, connections: connections, hooks: hooksStatus, nudgeOff: settings.hooksNudgeOff
            ),
            installFailure: TrayNoticeModel.installFailure(
                connections: connections, nudgeOff: settings.hooksNudgeOff, lang: lang
            ),
            justConnected: setupConnected.map { connected in AgentID.priority.filter(connected.contains) }
        )
    }

    /// At most one notice, with one action (`TrayNoticeModel.pick`).
    var trayNotice: TrayNoticeModel? { TrayNoticeModel.pick(trayNoticeInput) }

    func performTrayNotice(_ action: TrayNoticeModel.Action) {
        switch action {
        case .connect: connectFromSetup()
        case .dismissSetup: land(\.setupConnected, nil)
        case .openHooksSettings: openSettings(focus: .waitingSignals)
        case .openNotificationSettings: PulseNotify.openSystemSettings()
        case .enableNotifications: PulseNotify.requestAuthorizationAfterUserAction()
        }
    }

    // MARK: - Row intents

    /// Say what happened, briefly. Long enough to read, short enough that it
    /// never settles in and becomes row furniture.
    func noteRowAction(_ key: SessionKey, _ notice: RowNotice) {
        rowActionNotices[key] = notice
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8 * 1_000_000_000)
            guard let self, self.rowActionNotices[key] == notice else { return }
            self.rowActionNotices.removeValue(forKey: key)
        }
    }

    /// Go to the row's terminal. The landing plan was made by the projection
    /// that produced this row, and a window can close between then and the
    /// click. Say how it landed, never rounded up: exact says nothing, the
    /// app alone says so (and where macOS's Automation permission is when a
    /// script was tried), and nothing reached says so and re-reads — the
    /// next row either carries a handle that works or stops offering one.
    ///
    /// The landing runs off the main thread: each step may wait on a child
    /// process (osascript, tmux, a terminal's CLI) and the first AppleScript
    /// waits while macOS shows its Automation question. The menu bar and the
    /// tray never freeze behind it.
    func focusTerminal(_ row: AgentRow) {
        Task { @MainActor [weak self] in
            _ = await self?.land(row)
        }
    }

    /// Runs the row's plan off the main actor; reports on it.
    @discardableResult
    func land(_ row: AgentRow) async -> Bool {
        let plan = row.landingPlan
        let clickedMs = ScanEngine.nowMs()
        let outcome = await Task.detached(priority: .userInitiated) { TerminalFocus.land(plan) }.value
        // Seen once the person is there: a click that reached nothing leaves
        // the result where it was, and its row says why. Stamped with the
        // click: a landing can wait on macOS's Automation question, and what
        // the session did meanwhile has not been looked at.
        if outcome != .failed { markTurnSeen(row, atMs: clickedMs) }
        switch outcome {
        case .exact:
            return true
        case .window:
            noteRowAction(row.key, RowNotice(text: tr(.focusWindowOnly)))
            return true
        case .appOnly:
            noteRowAction(row.key, RowNotice.appOnly(row: row, lang: lang))
            return true
        case .failed:
            noteRowAction(row.key, RowNotice(text: tr(.focusFailed)))
            engine.refresh(reason: "focus-failed")
            return false
        }
    }

    func focusAgent(idRaw: String, session: String = "", rowKey: String = "") {
        let row = BannerRoute.target(in: rows, idRaw: idRaw, session: session, rowKey: rowKey)
        guard let row, row.canFocusTerminal else {
            // Nowhere to go: the tray opens on the row, its result still on
            // the card.
            route(target: row?.key, focused: false)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let focused = await self.land(row)
            self.route(target: row.key, focused: focused)
        }
    }

    private func route(target: SessionKey?, focused: Bool) {
        switch BannerRoute.decide(target: target, focused: focused) {
        case .terminal:
            return
        case .tray:
            requestTrayReveal(key: target ?? rows.first { $0.isBlocked || $0.isYourTurn }?.key)
        }
    }

    /// The row's "that's handled": a wait is ignored, a result was looked at.
    func dismiss(_ row: AgentRow) {
        if row.isBlocked { dismissWaiting(row) } else { markTurnSeen(row) }
    }

    func markTurnSeen(_ row: AgentRow, atMs ms: Int64 = ScanEngine.nowMs()) {
        guard row.isYourTurn, !row.session.isEmpty else { return }
        writeDismissal(row, event: AttentionRecord.seenEvent, atMs: ms)
    }

    func dismissWaiting(_ row: AgentRow) {
        guard row.isBlocked else { return }
        notifier.dismissed(row.key)
        writeDismissal(row, event: AttentionRecord.dismissEvent, atMs: ScanEngine.nowMs())
    }

    /// The app's own lines, one at a time, off the main thread: the event
    /// log is locked, and a click must not wait on it.
    private static let dismissWrites = DispatchQueue(label: PulseVersion.bundleID + ".attention-dismiss", qos: .userInitiated)

    /// A `dismiss` line: applied to the book at once (the row moves under
    /// the click), appended to the event log off the main thread. The watch
    /// reads it back under its `seq`; the book has already applied it, and a
    /// second clear changes nothing.
    private func writeDismissal(_ row: AgentRow, event: String, atMs ms: Int64) {
        let nowMs = ScanEngine.nowMs()
        let record = AttentionRecord.dismissal(
            agent: row.agent, session: row.session, cwd: row.cwd, ms: ms, event: event
        )
        // A preview fixture's rows are not the book's; leave them on screen.
        if !previewFixtureActive { engine.apply(records: [record], nowMs: nowMs) }
        Self.dismissWrites.async {
            EventLog.append(record, nowMs: nowMs)
        }
    }

    // MARK: - Hooks

    /// One install or removal of every agent's hook, one at a time
    /// (`HooksSupport.installQueue`; the buttons wait while one runs). An
    /// install clears "don't suggest hooks"; removing them sets it — a
    /// decision.
    func runHooks(
        _ job: HooksSupport.Job,
        agents: [AgentID]? = nil,
        then done: @escaping @MainActor @Sendable (HooksSupport.Status) -> Void = { _ in }
    ) {
        guard !hooksStatus.isWorking else { return }
        let previous = hooksStatus.failures
        land(\.hooksStatus, .working)
        // Only bulk removal disables the setup nudge; any install re-enables it.
        if agents == nil || job == .install {
            let nudgeOff = agents == nil && job == .uninstall
            if settings.hooksNudgeOff != nudgeOff {
                settings.hooksNudgeOff = nudgeOff
                if started { settings.save() }
            }
        }
        // `Task` inherits this class's main-actor isolation, so the assignment
        // lands on main while the hook installer stays off it.
        Task { [weak self] in
            let (status, installs, configs) = await Task.detached(priority: .userInitiated) {
                let status: HooksSupport.Status
                switch job {
                case .install: status = HooksSupport.install(agents: agents, previous: previous)
                case .uninstall: status = HooksSupport.uninstall(agents: agents, previous: previous)
                }
                return (status, HooksSupport.inspectAll(), HooksSupport.configAll())
            }.value
            self?.land(\.hooksStatus, status)
            self?.land(\.hookInstalls, installs)
            // What the configs say now (an off switch, the file's time).
            self?.land(\.hookConfigs, configs)
            done(status)
        }
    }

    /// The setup card's one click: install the hooks of every agent on this
    /// Mac, then ask macOS to allow banners (asked only if it never was),
    /// then show what is left — Codex's trust step, and that sessions
    /// already running appear after their next step.
    func connectFromSetup() {
        let before = hookedAgents
        runHooks(.install) { [weak self] _ in
            PulseNotify.requestAuthorizationAfterUserAction()
            guard let self else { return }
            let connected = self.hookedAgents.subtracting(before)
            if !connected.isEmpty { self.land(\.setupConnected, connected) }
        }
    }
}
