import Foundation
@testable import PulseKit

/// Pure surface fixtures for `PulseQA --capture-surfaces` and unit tests.
/// Every name in `names` matches a `Fixture` built in `all(lang:)`
/// (`scripts/surface_check.py` enforces it).
enum SurfaceFixtures {
    enum Value {
        case row(TrayRowModel, selected: Bool, lang: ResolvedLanguage)
        case header(TrayHeaderModel)
        case notice(TrayNoticeModel)
        case settings(SettingsModel)
    }

    struct Fixture {
        var name: String
        var width: Double
        var value: Value
    }

    static let names = [
        "row-decision-allow",
        "row-decision-danger",
        "row-waiting-terminal",
        "row-running",
        "row-done",
        "row-stalled",
        "header-mixed",
        "notice-setup",
        "settings-minimal",
    ]

    static let nowMs: Int64 = 1_760_000_000_000

    static func all(lang: ResolvedLanguage) -> [Fixture] {
        let trayWidth = 408.0
        let settingsWidth = 480.0

        var claudeRow = AgentRow(
            key: SessionKey(.claude, "s-claude"),
            status: .needsYou(Block(kind: .permission, ask: "Bash: swift test --filter DecisionTests", sinceMs: nowMs - 14_000))
        )
        claudeRow.session = "s-claude"
        claudeRow.cwd = "/Users/dev/code/Pulse"
        claudeRow.branch = "v41-rebuild"
        claudeRow.task = "Verify in-place approval flow"
        claudeRow.liveProcess = true
        claudeRow.landingPlan = LandingPlan(steps: [.activateApp(bundleIDs: ["com.googlecode.iterm2"])])

        let safeDecision = PendingDecision(
            id: "dec-safe",
            key: claudeRow.key,
            agent: .claude,
            tool: "Bash",
            fullText: "swift test --filter DecisionTests",
            dangerous: false,
            canBannerAllow: true,
            createdAtMs: nowMs - 14_000
        )

        var dangerRow = AgentRow(
            key: SessionKey(.opencode, "s-open"),
            status: .needsYou(Block(kind: .permission, ask: "rm -rf ./build && git push --force origin main", sinceMs: nowMs - 45_000))
        )
        dangerRow.session = "s-open"
        dangerRow.cwd = "/Users/dev/code/Pulse"
        dangerRow.task = "Clean build artifacts"
        dangerRow.liveProcess = true
        dangerRow.landingPlan = LandingPlan(steps: [.activateApp(bundleIDs: ["com.apple.Terminal"])])

        let dangerDecision = PendingDecision(
            id: "dec-danger",
            key: dangerRow.key,
            agent: .opencode,
            tool: "bash",
            fullText: "rm -rf ./build && git push --force origin main",
            dangerous: true,
            canBannerAllow: false,
            createdAtMs: nowMs - 45_000
        )

        var piRow = AgentRow(
            key: SessionKey(.pi, "s-pi"),
            status: .needsYou(Block(kind: .question, ask: "Should we keep the legacy TSV fallback for offline hooks?", sinceMs: nowMs - 90_000))
        )
        piRow.session = "s-pi"
        piRow.cwd = "/Users/dev/code/Pulse"
        piRow.task = "Confirm transport fallback"
        piRow.liveProcess = true
        piRow.landingPlan = LandingPlan(steps: [.activateApp(bundleIDs: ["com.apple.Terminal"])])

        var runningRow = AgentRow(key: SessionKey(.codex, "s-codex"), status: .running(stalled: false))
        runningRow.session = "s-codex"
        runningRow.cwd = "/Users/dev/code/Pulse"
        runningRow.task = "Refactor socket protocol tests"
        runningRow.liveProcess = true
        let runningFacts = SessionFacts(
            lastStep: SessionBook.Step(tool: "Edit", target: "PulseSocket.swift", ms: nowMs - 12_000),
            turnStartMs: nowMs - 180_000,
            lastEventMs: nowMs - 12_000
        )

        var doneRow = AgentRow(key: SessionKey(.cursor, "s-cursor"), status: .yourTurn(sinceMs: nowMs - 60_000))
        doneRow.session = "s-cursor"
        doneRow.cwd = "/Users/dev/code/Pulse"
        doneRow.task = "Update menu bar copy"
        doneRow.liveProcess = true
        let doneFacts = SessionFacts(
            lastWords: "All 4 settings sections updated and verified.",
            lastEventMs: nowMs - 60_000
        )

        var stalledRow = AgentRow(key: SessionKey(.pi, "s-stalled"), status: .running(stalled: true))
        stalledRow.session = "s-stalled"
        stalledRow.cwd = "/Users/dev/code/Pulse"
        stalledRow.task = "Check libproc process matching"
        stalledRow.liveProcess = true
        let stalledFacts = SessionFacts(
            lastStep: SessionBook.Step(tool: "Bash", target: "swift build", ms: nowMs - 600_000),
            turnStartMs: nowMs - 900_000,
            lastEventMs: nowMs - 600_000
        )

        let headerModel = TrayHeaderModel.make(
            counts: TrayState.Counts(rows: [claudeRow, dangerRow, runningRow, stalledRow, doneRow]),
            lang: lang
        )

        let noticeModel = TrayNoticeModel.pick(TrayNoticeModel.Input(
            lang: lang,
            notifyAuthorized: true,
            bannerFailed: false,
            unconnected: [.claude, .opencode]
        ))!

        let connections = [
            Connection.make(agent: .claude, probed: .complete, failure: nil, heard: Connection.Heard(event: AgentID.claude.spec.hooks.events.first?.name ?? "", ms: nowMs - 14_000), ignored: nil, configDirMissing: false, config: Connection.Config(), logWhole: true),
            Connection.make(agent: .opencode, probed: .complete, failure: nil, heard: Connection.Heard(event: AgentID.opencode.spec.hooks.events.first?.name ?? "", ms: nowMs - 45_000), ignored: nil, configDirMissing: false, config: Connection.Config(), logWhole: true),
            Connection.make(agent: .codex, probed: .complete, failure: nil, heard: nil, ignored: nil, configDirMissing: false, config: Connection.Config(), logWhole: true),
        ]
        var settingsModel = SettingsModel(
            lang: lang,
            launchAtLogin: true,
            notifications: .allowed,
            hooksStatus: HooksSupport.Status.ready().label(installed: 3, lang: lang),
            hooksInstalled: true,
            hookAgents: SettingsModel.hookAgents(connections: connections, present: [.claude, .opencode, .codex], nowMs: nowMs, lang: lang),
            absentAgents: [.cursor, .copilot, .pi],
            version: "Pulse 41.0.0",
            buildWarning: nil
        )
        settingsModel.globalShortcut = true
        settingsModel.shortcutChoice = .controlOptionCommandP

        return [
            Fixture(name: "row-decision-allow", width: trayWidth, value: .row(
                TrayRowModel.make(.init(row: claudeRow, decision: safeDecision, showBranch: true, lang: lang, nowMs: nowMs)),
                selected: true,
                lang: lang
            )),
            Fixture(name: "row-decision-danger", width: trayWidth, value: .row(
                TrayRowModel.make(.init(row: dangerRow, decision: dangerDecision, lang: lang, nowMs: nowMs)),
                selected: false,
                lang: lang
            )),
            Fixture(name: "row-waiting-terminal", width: trayWidth, value: .row(
                TrayRowModel.make(.init(row: piRow, lang: lang, nowMs: nowMs)),
                selected: false,
                lang: lang
            )),
            Fixture(name: "row-running", width: trayWidth, value: .row(
                TrayRowModel.make(.init(row: runningRow, facts: runningFacts, lang: lang, nowMs: nowMs)),
                selected: false,
                lang: lang
            )),
            Fixture(name: "row-done", width: trayWidth, value: .row(
                TrayRowModel.make(.init(row: doneRow, facts: doneFacts, lang: lang, nowMs: nowMs)),
                selected: false,
                lang: lang
            )),
            Fixture(name: "row-stalled", width: trayWidth, value: .row(
                TrayRowModel.make(.init(row: stalledRow, facts: stalledFacts, lang: lang, nowMs: nowMs)),
                selected: false,
                lang: lang
            )),
            Fixture(name: "header-mixed", width: trayWidth, value: .header(headerModel)),
            Fixture(name: "notice-setup", width: trayWidth, value: .notice(noticeModel)),
            Fixture(name: "settings-minimal", width: settingsWidth, value: .settings(settingsModel)),
        ]
    }
}
