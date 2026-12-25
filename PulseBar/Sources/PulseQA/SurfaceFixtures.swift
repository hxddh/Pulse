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
        case changes(ChangesModel)
        case settings(SettingsModel, page: SettingsModel.Page, diagnostics: Bool)
    }

    struct Fixture {
        var name: String
        var width: Double
        var value: Value
    }

    static let names = [
        "row-waiting",
        "row-result",
        "row-result-long",
        "row-result-open",
        "row-result-background",
        "row-result-failed",
        "row-result-line",
        "row-result-unchanged",
        "row-running",
        "row-running-together",
        "row-running-plan",
        "row-stalled",
        "row-quiet",
        "header-results",
        "header-waiting",
        "header-running",
        "notice-setup",
        "changes",
        "settings-general",
        "settings-agents",
        "settings-diagnostics",
        "settings-about",
    ]

    static let nowMs: Int64 = 1_760_000_000_000

    static func all(lang: ResolvedLanguage) -> [Fixture] {
        let trayWidth = 408.0
        let settingsWidth = 480.0

        let minute: Int64 = 60_000
        let terminal = LandingPlan(steps: [.activateApp(bundleIDs: ["com.googlecode.iterm2"])])

        func row(_ agent: AgentID, _ status: AgentRow.Status, task: String, project: String = "Pulse", branch: String = "") -> AgentRow {
            var value = AgentRow(key: SessionKey(agent, "s-\(agent.rawValue)-\(task.count)"), status: status)
            value.session = "s-\(agent.rawValue)"
            value.cwd = "/Users/dev/code/\(project)"
            value.branch = branch
            value.task = task
            value.liveProcess = true
            value.landingPlan = terminal
            return value
        }

        let waiting = row(
            .claude, .needsYou(Block(kind: .question, ask: "Keep the old settings file, or move it to the new folder?", sinceMs: nowMs - 4 * minute)),
            task: "Move settings to the shared container"
        )
        let result = row(.claude, .yourTurn(sinceMs: nowMs - 3 * minute), task: "Fix the login redirect loop", branch: "fix-login")
        let resultFacts = SessionFacts(
            lastWords: "Fixed. The callback kept the old state token, so every sign-in started over. The token is now replaced on each request, and three tests cover it.",
            turnStartMs: nowMs - 17 * minute, lastEventMs: nowMs - 3 * minute,
            turnDenied: 1, turnFiles: ["a", "b", "c"], background: true
        )
        // As Git tells it: a second agent in the same folder.
        let changedFiles = [
            TurnChanges.File(path: "src/auth/callback.ts", added: 38, removed: 21, uncommitted: true),
            TurnChanges.File(path: "src/auth/state.ts", added: 24, removed: 9, uncommitted: true),
            TurnChanges.File(path: "tests/auth/redirect.test.ts", added: 58, removed: 0, uncommitted: true, untracked: true),
        ]
        let resultChanges = TurnChanges(root: "/Users/dev/code/Pulse", files: changedFiles, sharedWith: [.codex])
        let longChanges = TurnChanges(
            root: "/Users/dev/code/Studio",
            files: (1...5).map { TurnChanges.File(path: "Sources/Cache/File\($0).swift", added: 41, removed: 7, committed: true) },
            clashes: [.init(agent: .claude, path: "Sources/Cache/File1.swift")]
        )
        // A long outcome, folded to its start and its end, and whole.
        let long = row(.codex, .yourTurn(sinceMs: nowMs - 4 * minute), task: "Move the image cache to disk", project: "Studio")
        let longFacts = SessionFacts(
            lastWords: """
            ## Summary
            The image cache now lives on disk and survives a restart.

            - `ImageStore` writes each image once, by its hash
            - Old entries leave after 30 days or 500 MB
            - The settings page shows the size and a **Clear** button
            - Thumbnails still come from memory
            - Added 14 tests; 12 pass

            `testEviction` and `testMigration` still fail on the old format. Should I drop support for it?
            """,
            turnStartMs: nowMs - 42 * minute, lastEventMs: nowMs - 4 * minute, turnFiles: ["a", "b", "c", "d", "e"]
        )
        // A session Claude runs in the background: no terminal to go to.
        var background = row(.claude, .yourTurn(sinceMs: nowMs - 6 * minute), task: "Find the flaky upload test", project: "Client")
        background.landingPlan = LandingPlan()
        background.attachCommand = "claude attach 7f3a21bc"
        let backgroundFacts = SessionFacts(
            lastWords: "Found it: the test server closes the socket before the last chunk is read.",
            turnStartMs: nowMs - 31 * minute, lastEventMs: nowMs - 6 * minute
        )
        let failed = row(.codex, .yourTurn(sinceMs: nowMs - 12 * minute, failed: true), task: "Upgrade the image pipeline", project: "Studio")
        let failedFacts = SessionFacts(
            lastError: "stream disconnected before completion",
            turnStartMs: nowMs - 20 * minute, lastEventMs: nowMs - 12 * minute, failedTurn: true
        )
        let second = row(.cursor, .yourTurn(sinceMs: nowMs - 26 * minute), task: "Update the menu bar copy", project: "Client")
        let secondFacts = SessionFacts(
            lastWords: "All four settings pages are updated.", turnStartMs: nowMs - 30 * minute, lastEventMs: nowMs - 26 * minute
        )
        let running = row(.codex, .running(stalled: false), task: "Refactor the socket tests")
        let runningFacts = SessionFacts(
            lastStep: SessionBook.Step(tool: "Edit", target: "PulseSocket.swift", ms: nowMs - 12_000),
            turnStartMs: nowMs - 6 * minute, lastEventMs: nowMs - 12_000
        )
        let planned = row(.claude, .running(stalled: false), task: "Add offline sync", project: "Notes")
        let plannedFacts = SessionFacts(
            turnStartMs: nowMs - 22 * minute, lastEventMs: nowMs - 5_000,
            plan: SessionBook.PlanProgress(done: 3, total: 7, now: "Write the conflict tests", ms: nowMs - minute)
        )
        let stalled = row(.pi, .running(stalled: true), task: "Check the process detector")
        let stalledFacts = SessionFacts(
            lastStep: SessionBook.Step(tool: "Bash", target: "swift build", ms: nowMs - 25 * minute),
            turnStartMs: nowMs - 40 * minute, lastEventMs: nowMs - 25 * minute
        )
        let quiet = row(.opencode, .recent(.atPrompt), task: "Audit the settings copy", project: "Docs")
        let quietFacts = SessionFacts(lastWords: "Two strings were out of date.", lastEventMs: nowMs - 9 * minute)

        func header(_ rows: [AgentRow]) -> TrayHeaderModel {
            TrayHeaderModel.make(counts: TrayState.Counts(rows: rows), lang: lang)
        }
        func face(_ row: AgentRow, _ facts: SessionFacts = SessionFacts(), changes: TurnChanges? = nil, together: [AgentID] = [], branch: Bool = false, expanded: Bool = false, wordsOpen: Bool = false, selected: Bool = false) -> Value {
            .row(
                TrayRowModel.make(.init(row: row, facts: facts, changes: changes, together: together, showBranch: branch, expanded: expanded, wordsOpen: wordsOpen, lang: lang, nowMs: nowMs)),
                selected: selected, lang: lang
            )
        }

        var changesModel = ChangesModel(lang: lang, title: "Fix the login redirect loop", place: "Claude · Pulse · fix-login", changes: resultChanges)
        changesModel.selected = changedFiles[0].path
        changesModel.detail = .lines(FilePatch.parse("""
        @@ -12,6 +12,8 @@
         export async function callback(req: Request) {
           const { code, state } = parse(req.url)
        -  const saved = session.state
        +  const saved = await takeState(session.id)
        +  if (!saved) return restart(req)
           if (state !== saved) {
             return restart(req)
           }
        @@ -40,4 +42,5 @@
           const token = await exchange(code)
        -  session.token = token
        +  await session.replace({ token, state: newState() })
        +  log.info("signed in")
           return redirect(session.next)
        """))

        let noticeModel = TrayNoticeModel.pick(TrayNoticeModel.Input(
            lang: lang,
            notifyAuthorized: true,
            bannerFailed: false,
            unconnected: [.claude, .opencode]
        ))!

        func connection(_ agent: AgentID, _ install: Connection.Install, heardAgoMs: Int64?) -> Connection {
            Connection.make(
                agent: agent, probed: install, failure: nil,
                heard: heardAgoMs.map { Connection.Heard(event: agent.spec.hooks.events.first?.name ?? "", ms: nowMs - $0) },
                ignored: nil, configDirMissing: false, config: Connection.Config(), logWhole: true
            )
        }
        let connections = [
            connection(.claude, .complete, heardAgoMs: 14_000),
            connection(.codex, .complete, heardAgoMs: 5 * minute),
            connection(.opencode, .outdatedModule, heardAgoMs: 45_000),
            connection(.pi, .notInstalled, heardAgoMs: nil),
        ]
        var settingsModel = SettingsModel(
            lang: lang,
            launchAtLogin: true,
            notifications: .allowed,
            hooksStatus: HooksSupport.Status.ready().label(installed: 3, lang: lang),
            hooksInstalled: true,
            hookAgents: SettingsModel.hookAgents(connections: connections, present: [.claude, .opencode, .codex, .pi], nowMs: nowMs, lang: lang),
            absentAgents: [.cursor, .copilot],
            version: "Pulse 46.0.0",
            buildWarning: nil
        )
        settingsModel.globalShortcut = true
        settingsModel.shortcutChoice = .controlOptionCommandP

        return [
            Fixture(name: "row-waiting", width: trayWidth, value: face(waiting, selected: true)),
            Fixture(name: "row-result", width: trayWidth, value: face(result, resultFacts, changes: resultChanges, branch: true, expanded: true)),
            Fixture(name: "row-result-long", width: trayWidth, value: face(long, longFacts, changes: longChanges, expanded: true, selected: true)),
            Fixture(name: "row-result-open", width: trayWidth, value: face(long, longFacts, expanded: true, wordsOpen: true)),
            Fixture(name: "row-result-background", width: trayWidth, value: face(background, backgroundFacts, expanded: true, selected: true)),
            Fixture(name: "row-result-failed", width: trayWidth, value: face(failed, failedFacts, expanded: true)),
            Fixture(name: "row-result-line", width: trayWidth, value: face(second, secondFacts, selected: true)),
            Fixture(name: "row-result-unchanged", width: trayWidth, value: face(second, secondFacts, changes: TurnChanges(root: "/w"), expanded: true, selected: true)),
            Fixture(name: "row-running", width: trayWidth, value: face(running, runningFacts)),
            Fixture(name: "row-running-together", width: trayWidth, value: face(running, runningFacts, together: [.claude])),
            Fixture(name: "row-running-plan", width: trayWidth, value: face(planned, plannedFacts)),
            Fixture(name: "row-stalled", width: trayWidth, value: face(stalled, stalledFacts)),
            Fixture(name: "row-quiet", width: trayWidth, value: face(quiet, quietFacts)),
            Fixture(name: "header-results", width: trayWidth, value: .header(header([result, failed, second, stalled, running, planned]))),
            Fixture(name: "header-waiting", width: trayWidth, value: .header(header([waiting, result, running]))),
            Fixture(name: "header-running", width: trayWidth, value: .header(header([running, planned]))),
            Fixture(name: "notice-setup", width: trayWidth, value: .notice(noticeModel)),
            Fixture(name: "changes", width: 920, value: .changes(changesModel)),
            Fixture(name: "settings-general", width: settingsWidth, value: .settings(settingsModel, page: .general, diagnostics: false)),
            Fixture(name: "settings-agents", width: settingsWidth, value: .settings(settingsModel, page: .agents, diagnostics: false)),
            Fixture(name: "settings-diagnostics", width: settingsWidth, value: .settings(settingsModel, page: .agents, diagnostics: true)),
            Fixture(name: "settings-about", width: settingsWidth, value: .settings(settingsModel, page: .about, diagnostics: false)),
        ]
    }
}
