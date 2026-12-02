import Foundation
import Testing
@testable import PulseApp
@testable import PulseQA
@testable import PulseKit

// Settings: the persisted settings and the Settings page model.

/// Settings are the one file Pulse keeps for the person: a `Codable` value
/// in `settings.json` — whether Pulse opens at login, and whether the
/// person removed the hooks on purpose.
@Suite("Settings")
struct PulseSettingsTests {
    private func roundTrip(_ settings: PulseSettings) throws -> PulseSettings {
        let data = try JSONEncoder().encode(settings)
        return try JSONDecoder().decode(PulseSettings.self, from: data)
    }

    private func decode(_ json: String) throws -> PulseSettings {
        try JSONDecoder().decode(PulseSettings.self, from: Data(json.utf8))
    }

    /// A fresh home directory with the Application Support folder in it.
    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulse-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: PulseSettings.directory(home: home), withIntermediateDirectories: true
        )
        return home
    }

    // MARK: Round trip

    @Test func jsonRoundTripPreservesEverything() throws {
        var original = PulseSettings()
        original.launchAtLogin = true
        original.hooksNudgeOff = true
        original.globalShortcut = false
        original.directJumpShortcut = true
        original.shortcut = .optionCommandP
        original.groupByProject = true
        original.menuBarStyle = .counts
        original.floatingBeacon = true
        original.beaconPlace = PulseSettings.BeaconPlace(x: 1200.5, y: 840, anchorRight: false)
        original.notificationSound = .distinct
        original.quietUntilMs = 1_700_000_000_000
        original = original.setting(.claude, .off).setting(.pi, .waitsAndLongTurns)
        original = original.setting(.cursor, .waitsAndTurns).setting(.copilot, .waits)
        #expect(original.mutedAgents == [.claude])
        #expect(original.notifiesDone(.cursor))
        #expect(original.notifiesLongTurns(.pi))
        #expect(original.banners[.copilot] == nil, "the default is not stored")
        #expect(original.isQuiet(at: 1_699_999_000_000))
        #expect(!original.isQuiet(at: 1_700_000_000_000))
        #expect(original.quietRemaining(at: 1_699_999_000_000, lang: .en) != nil)
        #expect(original.quietRemaining(at: 1_700_000_000_000, lang: .en) == nil)
        let reparsed = try roundTrip(original)
        #expect(reparsed == original)
    }

    @Test func defaultsAreTheQuietOnes() throws {
        let d = PulseSettings()
        #expect(!d.launchAtLogin)
        #expect(!d.hooksNudgeOff)
        #expect(d.globalShortcut, "the shortcut is on until turned off")
        #expect(!d.directJumpShortcut)
        #expect(d.mutedAgents.isEmpty)
        #expect(AgentID.allCases.allSatisfy { d.banner($0) == .waits }, "a banner when it needs you; finished turns stay quiet")
        #expect(!d.notifiesAnyTurn)
        #expect(d.notificationSound == .default)
        #expect(d.quietUntilMs == 0)
        #expect(d.menuBarStyle == .minimal)
        #expect(!d.floatingBeacon, "the beacon floats over every Space: off until asked for")
        let reparsed = try roundTrip(d)
        #expect(reparsed == d)
    }

    /// Only the current keys are written: nothing else is a setting.
    @Test func onlyTheCurrentKeysAreWritten() throws {
        let data = try JSONEncoder().encode(PulseSettings())
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let keys = Set(object?.keys.map { $0 } ?? [])
        #expect(keys == [
            "launchAtLogin", "hooksNudgeOff", "globalShortcut", "directJumpShortcut",
            "banners", "notificationSound",
            "quietUntilMs", "shortcut", "groupByProject", "menuBarStyle", "floatingBeacon",
        ])
    }

    /// The beacon's place is written only once it has one, and a place
    /// that is not a pair of finite numbers is no place.
    @Test func theBeaconPlaceIsASettingOnceItHasOne() throws {
        var placed = PulseSettings()
        placed.beaconPlace = PulseSettings.BeaconPlace(x: 10, y: 20, anchorRight: true)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(placed)) as? [String: Any]
        #expect(object?["beaconPlace"] != nil)
        #expect(try decode(#"{"beaconPlace": {"x": 1, "y": 2, "anchorRight": false}}"#).beaconPlace
                == PulseSettings.BeaconPlace(x: 1, y: 2, anchorRight: false))
        #expect(try decode(#"{"beaconPlace": {"x": "left"}}"#).beaconPlace == nil)
    }

    // MARK: Tolerance

    @Test func anEmptyObjectYieldsDefaults() throws {
        let decoded = try decode("{}")
        #expect(decoded == PulseSettings())
    }

    /// A key Pulse does not know is ignored, never read into a setting.
    @Test func unknownKeysAreIgnored() throws {
        let decoded = try decode(#"{"someFutureKey": 42, "language": "zh", "hooksNudgeOff": true}"#)
        #expect(decoded.hooksNudgeOff)
        #expect(!decoded.launchAtLogin)
    }

    /// An agent or a choice Pulse does not know is dropped, the rest kept.
    @Test func anUnknownBannerEntryIsDropped() throws {
        let decoded = try decode(#"{"banners": {"pi": "off", "someday": "off", "claude": "sometimes"}}"#)
        #expect(decoded.banners == [.pi: .off])
        #expect(decoded.isMuted(.pi))
        #expect(!decoded.isMuted(.claude))
    }

    /// 40.2's three settings become one choice per agent, read once and
    /// never written again.
    @Test func fortyTwoBannerSettingsCarryOver() throws {
        let old = try decode(#"{"mutedAgents": ["claude", "someday"], "notifyDoneAgents": ["codex"], "notifyLongTurnSeconds": 120}"#)
        #expect(old.banner(.claude) == .off)
        #expect(old.banner(.codex) == .waitsAndTurns)
        #expect(old.banner(.pi) == .waitsAndLongTurns, "the long-turn reminder was for every other agent")
        let quiet = try decode(#"{"mutedAgents": ["pi"]}"#)
        #expect(quiet.banner(.pi) == .off)
        #expect(quiet.banner(.claude) == .waits)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any]
        #expect(object?["mutedAgents"] == nil && object?["notifyDoneAgents"] == nil && object?["notifyLongTurnSeconds"] == nil)
        #expect(try decode(#"{"banners": {}, "mutedAgents": ["claude"]}"#).banner(.claude) == .waits,
                "once there is a `banners`, the old keys are history")
    }

    /// A chord Pulse does not offer reads as the default one.
    @Test func anUnknownShortcutIsTheDefault() throws {
        #expect(try decode(#"{"shortcut": "hyperK"}"#).shortcut == .default)
        #expect(try decode(#"{"shortcut": "optionCommandP"}"#).shortcut == .optionCommandP)
    }

    @Test func aWrongTypeCostsOnlyThatField() throws {
        let decoded = try decode(#"{"launchAtLogin": "yes", "hooksNudgeOff": true}"#)
        #expect(!decoded.launchAtLogin)
        #expect(decoded.hooksNudgeOff)
    }

    // MARK: On disk

    @Test func saveThenLoadRoundTrips() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var settings = PulseSettings()
        settings.launchAtLogin = true
        let saved = settings.save(home: home)
        #expect(saved)
        let loaded = PulseSettings.load(home: home)
        #expect(loaded == settings)
    }

    @Test func theFileIsPrivate() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        PulseSettings().save(home: home)
        let attributes = try FileManager.default.attributesOfItem(atPath: PulseSettings.fileURL(home: home).path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    @Test func noFileMeansDefaults() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let present = PulseSettings.loadIfPresent(home: home)
        #expect(present == nil)
        let loaded = PulseSettings.load(home: home)
        #expect(loaded == PulseSettings())
    }
}

/// The Settings page as a value: one page of three sections, deep links,
/// Install all / Remove all.
@Suite("Settings model")
struct SettingsModelTests {
    @Test func settingsIsOnePageOfThreeSections() {
        #expect(SettingsModel.sections == [.general, .notifications, .hooks])
        let titles = SettingsModel.sections.map { SettingsModel.title($0, lang: .zh) }
        #expect(Set(titles).count == titles.count, "every section has its own name")
    }

    @Test func deepLinksLandOnTheirSection() {
        #expect(SettingsModel.section(for: .waitingSignals) == .hooks)
        #expect(SettingsModel.section(for: .notifications) == .notifications)
    }

    @Test func notificationsSayWhatMacOSAllows() {
        #expect(SettingsModel.notifications(nil) == .notAsked)
        #expect(SettingsModel.notifications(false) == .denied)
        #expect(SettingsModel.notifications(true) == .allowed)
    }

    @MainActor
    @Test func theSettingsPageReadsSettingsNotScans() {
        let store = StatusStore(lang: .en)
        store.notifyAuthorized = false
        let model = store.settingsModel
        #expect(model.notifications == .denied)
        #expect(model.lang == .en)
    }

    /// Hooks are installed and removed for every agent at once; a line per
    /// agent says its state, never offers its own button.
    @Test func theHookButtonsAreInstallAllAndRemoveAll() {
        #expect(SettingsModel.hooksJob(.installHooks) == .install)
        #expect(SettingsModel.hooksJob(.uninstallHooks) == .uninstall)
        #expect(SettingsModel.hooksJob(.copyReport) == nil)
        #expect(SettingsModel.hooksJob(.openReleases) == nil)
    }

    /// A job keeps what it knew of agents it did not touch: an install
    /// that skips an agent not on this Mac does not forget why its last
    /// install failed.
    @Test func aJobKeepsTheFailuresOfAgentsItDidNotTouch() {
        let results = [HooksInstaller.AgentResult(agent: .claude, report: "", failure: nil)]
        let kept = HooksSupport.failures(after: results, keeping: [.opencode: .invalidJSON, .claude: .unwritable])
        #expect(kept == [.opencode: .invalidJSON], "Claude was done again; OpenCode's reason stays")
        let failedAgain = [HooksInstaller.AgentResult(agent: .opencode, report: "", failure: .hasComments)]
        let replaced = HooksSupport.failures(after: failedAgain, keeping: [.opencode: .invalidJSON])
        #expect(replaced == [.opencode: .hasComments], "this run's reason wins")
    }

    /// The login toggle shows what macOS says: on while approval is
    /// pending (with a line to Login Items), off when macOS did not take it
    /// (with a line saying so), and what was asked until macOS is read.
    @Test func theLoginToggleShowsWhatMacOSSays() {
        let pending = SettingsModel.loginLine(asked: true, state: .requiresApproval)
        #expect(pending.isOn)
        #expect(pending.note == .needsApproval)
        let refused = SettingsModel.loginLine(asked: true, state: .off)
        #expect(!refused.isOn)
        #expect(refused.note == .failed)
        let removedElsewhere = SettingsModel.loginLine(asked: false, state: .off)
        #expect(!removedElsewhere.isOn)
        #expect(removedElsewhere.note == nil)
        let enabled = SettingsModel.loginLine(asked: true, state: .enabled)
        #expect(enabled.isOn)
        #expect(enabled.note == nil)
        let unread = SettingsModel.loginLine(asked: true, state: nil)
        #expect(unread.isOn)
        #expect(unread.note == nil)
        #expect(LoginItemState.requiresApproval.isOn)
        #expect(!LoginItemState.unavailable.isOn)
    }

    @MainActor
    @Test func theSettingsPageShowsTheLoginItem() {
        let store = StatusStore(lang: .en)
        store.settings.launchAtLogin = true
        store.land(\.loginItem, .requiresApproval)
        let model = store.settingsModel
        #expect(model.launchAtLogin)
        #expect(model.loginNote == .needsApproval)
    }

    /// The footer's one way to a newer Pulse: the releases page, in the
    /// browser. Pulse itself never asks the network.
    @Test func releasesOpensTheReleasesPage() {
        #expect(SettingsModel.releasesURL == "https://github.com/hxddh/Pulse/releases")
        for lang in [ResolvedLanguage.en, .zh] {
            #expect(!L10n.t(.releases, lang).isEmpty)
        }
    }
}

/// The interface follows the system language: Chinese of any script reads
/// the one Chinese table, everything else English.
@Suite("System language")
@MainActor
struct SystemLanguageTests {
    @Test func theSystemLanguageIsOneOfTheTwoTables() {
        let system = ResolvedLanguage.system
        let code = Locale.preferredLanguages.first ?? "en"
        #expect(system == (code.hasPrefix("zh") ? .zh : .en))
    }
}

/// "Don't suggest hooks" is the person's decision, and it persists.
@Suite("Hooks nudge setting")
struct HooksNudgeSettingTests {
    @MainActor
    @Test func anUninstalledChoiceSilencesTheHooksNudge() {
        let store = StatusStore(lang: .en)
        store.installPreviewFixture("waiting")
        store.presentAgents = [.claude, .codex]
        store.notifyAuthorized = true
        #expect(!store.trayNoticeInput.unconnected.isEmpty)
        store.settings.hooksNudgeOff = true
        #expect(store.trayNoticeInput.unconnected.isEmpty)
    }
}

/// Exact Terminal / iTerm landing is always tried; macOS's own Automation
/// prompt is the consent. A Go that reaches the app only says so — and,
/// when a tab script was tried, where that permission is.
@Suite("Terminal automation")
struct TerminalAutomationTests {
    private func row(_ handle: String) -> AgentRow {
        var row = AgentRow(key: "claude|s1", status: .running(stalled: false))
        row.cwd = "/w/a"
        row.landing = LandingHandle(handle)
        row.landingPlan = LandingPlan.make(handle: row.landing, cwd: row.cwd)
        return row
    }

    @Test func anAppOnlyGoSaysWhereAutomationIsOnlyWhenAScriptWasTried() {
        let tab = RowNotice.appOnly(row: row("tty:/dev/ttys004;term:Apple_Terminal"), lang: .en)
        #expect(tab.text == L10n.t(.focusAppOnlyAutomation, .en))
        let ghostty = RowNotice.appOnly(row: row("tty:/dev/ttys002;term:ghostty"), lang: .en)
        #expect(ghostty.text == L10n.t(.focusAppOnlyAutomation, .en), "Ghostty's terminal search is a script too")
        let warp = RowNotice.appOnly(row: row("tty:/dev/ttys002;term:WarpTerminal"), lang: .en)
        #expect(warp.text == L10n.t(.focusAppOnly, .en), "Warp: no script was tried")
    }
}

/// Opening Pulse again — Finder, Spotlight, Raycast, a second copy — opens
/// the tray.
@Suite("Reopen")
@MainActor
struct ReopenTests {
    @Test func reopeningOpensTheTrayOnTheOldestWait() {
        let store = StatusStore(lang: .en)
        var opened = 0
        store.showTray = { opened += 1 }
        store.requestTrayReveal()
        #expect(opened == 1)
        let pending = store.takePendingReveal()
        #expect(pending == nil, "no row named: the tray selects the oldest wait itself")
    }
}

/// The page's additions: the shortcut's line, the agents whose banners can
/// be muted, and what the connection test found.
@Suite("Settings — shortcut, muting, connection test")
struct SettingsAdditionsTests {
    @Test func theShortcutLineSaysWhenMacOSRefusedTheChord() {
        #expect(SettingsModel.shortcutNote(on: true, registered: false, lang: .en)?.contains("⌃⌥⌘P") == true)
        #expect(SettingsModel.shortcutNote(on: true, registered: true, lang: .en) == nil)
        #expect(SettingsModel.shortcutNote(on: false, registered: false, lang: .en) == nil, "off says nothing")
        #expect(SettingsModel.shortcutNote(on: true, registered: nil, lang: .en) == nil)
    }

    /// One row per agent on this Mac; an agent that cannot report a wait
    /// is not offered "none" beside "when it needs you" — they are the same.
    @Test func eachAgentOnThisMacHasOneBannerRow() {
        #expect(SettingsModel.bannerAgents(present: [.codex, .claude, .pi]) == AgentID.priority.filter { [.codex, .claude, .pi].contains($0) })
        #expect(!SettingsModel.bannerAgents(present: [.claude]).contains(.copilot), "not on this Mac")
        #expect(SettingsModel.bannerOptions(for: .claude) == [.off, .waits, .waitsAndLongTurns, .waitsAndTurns])
        #expect(SettingsModel.bannerOptions(for: .codex) == [.waits, .waitsAndLongTurns, .waitsAndTurns])
        #expect(SettingsModel.bannerLabel(.waits, for: .codex, lang: .zh) == "不发")
        #expect(SettingsModel.bannerLabel(.waitsAndTurns, for: .codex, lang: .zh) == "每轮结束时")
        #expect(SettingsModel.bannerLabel(.waits, for: .claude, lang: .zh) == "需要你时")
        #expect(SettingsModel.bannerLabel(.waitsAndLongTurns, for: .claude, lang: .en) == "When it needs you, and long turns end")
    }

    @Test func theConnectionTestSaysWhatItFound() {
        let now: Int64 = 1_800_000_000_000
        #expect(SettingsModel.pingLine(nil, nowMs: now, lang: .en) == nil)
        let ok = SettingsModel.pingLine(.ok(atMs: now), nowMs: now, lang: .en)
        #expect(ok?.warning == false)
        #expect(ok?.text.hasPrefix("Connected") == true)
        #expect(SettingsModel.pingLine(.noAnswer, nowMs: now, lang: .zh)?.warning == true)
        #expect(SettingsModel.pingLine(.noLauncher, nowMs: now, lang: .en)?.warning == true)
    }
}

/// Settings → Hooks says what macOS allows for each running terminal's
/// tab search; a denial is a warning with a way to fix it.
@Suite("Automation lines")
struct AutomationLineTests {
    @Test func onlyRunningTerminalsAreSaidAndADenialWarns() {
        let lines = SettingsModel.automationLines([
            LandingPlan.terminalBundleID: .denied,
            LandingPlan.iTermBundleID: .notRunning,
        ], lang: .en)
        #expect(lines.count == 1)
        #expect(lines.first?.name.contains("Terminal") == true)
        #expect(lines.first?.warning == true)
        let allowed = SettingsModel.automationLines([LandingPlan.iTermBundleID: .allowed], lang: .zh)
        #expect(allowed.first?.warning == false)
        #expect(allowed.first?.text == L10n.t(.automationAllowed, .zh))
        #expect(SettingsModel.automationLines([:], lang: .en).isEmpty)
        let ghostty = SettingsModel.automationLines([LandingPlan.ghosttyBundleID: .notAsked], lang: .en)
        #expect(ghostty.first?.name.contains("Ghostty") == true, "Ghostty's terminal search is AppleScript too")
    }

    @Test func theRefusedChordIsTheOneChosen() {
        let note = SettingsModel.shortcutNote(on: true, registered: false, choice: .optionCommandP, lang: .en)
        #expect(note?.contains("⌥⌘P") == true)
        let directNote = SettingsModel.directJumpNote(on: true, registered: false, lang: .zh)
        #expect(directNote?.contains("⌃⌥⌘↩") == true)
        #expect(SettingsModel.directJumpNote(on: false, registered: false, lang: .en) == nil)
        #expect(SettingsModel.menuBarStyleLabel(.compact, lang: .en) == "Icon only")
        #expect(SettingsModel.menuBarStyleLabel(.counts, lang: .zh) == "显示运行与完成计数")
    }
}
