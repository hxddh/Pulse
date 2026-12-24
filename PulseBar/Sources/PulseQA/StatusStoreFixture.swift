import Foundation
import AppKit
@testable import PulseApp
@testable import PulseKit

/// Preview fixtures — the QA driver's visual contract, not in the shipping app.
@MainActor
extension StatusStore {
    /// Deterministic visual contract for compact/crowded tray QA.
    ///
    /// `PulseQA --tray-fixture=<fixture>` only; the shipping app does not
    /// contain it. It feeds the real tray and catches
    /// count, state, grouping, alignment and density regressions without
    /// depending on whichever Agents happen to be running on a test machine.
    func installPreviewFixture(_ name: String) {
        previewFixtureActive = true
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var facts: [SessionKey: SessionFacts] = [:]

        func row(
            _ id: String,
            _ agent: AgentID,
            task: String,
            cwd: String = "/Users/me/code/Pulse",
            live: Bool = true,
            ageMinutes: Int = 1
        ) -> AgentRow {
            var value = AgentRow(key: SessionKey(agent, id), status: live ? .running(stalled: false) : .recent(.atPrompt))
            value.session = id
            value.task = task
            value.cwd = cwd
            value.liveProcess = live
            facts[value.key] = SessionFacts(lastEventMs: now - Int64(ageMinutes * 60 * 1000))
            return value
        }

        func process(_ agent: AgentID, pid: Int32) -> AgentRow {
            var value = AgentRow(key: .process(agent, pid: pid), status: .processOnly)
            value.liveProcess = true
            value.pid = pid
            return value
        }

        if name.hasPrefix("status-") {
            // One concrete row, so visual QA exercises the real tray layout
            // for that lamp state.
            var fixtureRow = row(
                "status-fixture",
                name == "status-stalled" ? .pi : (name == "status-waiting" ? .claude : .cursor),
                task: name == "status-waiting"
                    ? "Approve the packaging step"
                    : "Ship Signal Quality",
                cwd: "/Users/me/code/Pulse"
            )
            switch name {
            case "status-waiting":
                fixtureRow.status = .needsYou(Block(
                    kind: .permission,
                    ask: "Bash: ./scripts/release.sh --dry-run",
                    sinceMs: now - 8 * 60 * 1000
                ))
            case "status-stalled":
                fixtureRow.status = .running(stalled: true)
                facts[fixtureRow.key]?.lastEventMs = now - 25 * 60 * 1000
            case "status-running":
                facts[fixtureRow.key] = SessionFacts(
                    lastWords: "The fixtures pass.",
                    lastStep: SessionBook.Step(tool: "Bash", target: "swift test", ms: now - 60 * 1000),
                    turnStartMs: now - 14 * 60 * 1000,
                    lastEventMs: now - 60 * 1000
                )
            case "status-turn":
                // A result nobody has looked at: the blue lamp.
                facts[fixtureRow.key] = SessionFacts(
                    lastWords: "The release script now checks the signature before it uploads.",
                    turnStartMs: now - 21 * 60 * 1000,
                    lastEventMs: now - 3 * 60 * 1000,
                    turnFiles: ["a", "b"]
                )
                fixtureRow.status = .yourTurn(sinceMs: now - 3 * 60 * 1000)
            default:
                fixtureRow.liveProcess = false
                fixtureRow.status = .recent(.atPrompt)
            }
            landFixture([fixtureRow], facts: facts, title: name == "status-waiting" ? "1 · 8m" : "")
            return
        }

        if name == "results" {
            // A morning's worth: two results, one failed, work going on, and
            // the quiet ones folded.
            var done = row("claude-result", .claude, task: "Fix the login redirect loop", cwd: "/Users/me/code/Client")
            done.status = .yourTurn(sinceMs: now - 3 * 60 * 1000)
            done.landingPlan = LandingPlan(steps: [.activateApp(bundleIDs: ["com.apple.Terminal"])])
            facts[done.key] = SessionFacts(
                lastWords: "Fixed. The callback kept the old state token, so every sign-in started over. Three tests cover it.",
                turnStartMs: now - 17 * 60 * 1000, lastEventMs: now - 3 * 60 * 1000,
                turnDenied: 1, turnFiles: ["a", "b", "c"]
            )
            changes = [done.key: TurnChanges(root: done.cwd, files: [
                TurnChanges.File(path: "src/auth/callback.ts", added: 38, removed: 21, uncommitted: true),
                TurnChanges.File(path: "src/auth/state.ts", added: 24, removed: 9, uncommitted: true),
                TurnChanges.File(path: "tests/auth/redirect.test.ts", added: 58, removed: 0, uncommitted: true, untracked: true),
            ])]
            var failed = row("codex-failed", .codex, task: "Upgrade the image pipeline", cwd: "/Users/me/code/Studio")
            failed.status = .yourTurn(sinceMs: now - 12 * 60 * 1000, failed: true)
            facts[failed.key] = SessionFacts(
                lastError: "stream disconnected before completion", lastEventMs: now - 12 * 60 * 1000, failedTurn: true
            )
            let working = row("claude-plan", .claude, task: "Add offline sync", cwd: "/Users/me/code/Notes")
            facts[working.key] = SessionFacts(
                turnStartMs: now - 22 * 60 * 1000, lastEventMs: now - 5_000,
                plan: SessionBook.PlanProgress(done: 3, total: 7, now: "Write the conflict tests", ms: now - 60_000)
            )
            let edit = row("cursor-edit", .cursor, task: "Refine the empty states")
            facts[edit.key] = SessionFacts(
                lastStep: SessionBook.Step(tool: "Edit", target: "TrayView.swift", ms: now - 9_000),
                turnStartMs: now - 6 * 60 * 1000, lastEventMs: now - 9_000
            )
            let idle = row("opencode-idle", .opencode, task: "Audit the settings copy", live: false, ageMinutes: 9)
            landFixture([done, failed, edit, working, idle, process(.copilot, pid: 4103)], facts: facts, title: "2")
            return
        }

        if name == "coverage" {
            let codex = row("coverage-codex", .codex, task: "Ship runtime observability", cwd: "/Users/me/code/Pulse")
            let pi = process(.pi, pid: 4101)
            let cursor = row("coverage-cursor", .cursor, task: "Refine adapter coverage", cwd: "/Users/me/code/Client", live: false)
            hooksStatus = .ready()
            hookInstalls = Dictionary(uniqueKeysWithValues: AgentID.allCases.map { ($0, Connection.Install.complete) })
            landFixture([codex, pi, cursor], facts: facts, title: "")
            return
        }

        var waiting = row("claude-preview", .claude, task: "Approve the release build")
        waiting.status = .needsYou(Block(
            kind: .permission,
            ask: "Bash: ./scripts/release.sh 2.0.0 --commit",
            sinceMs: now - 8 * 60 * 1000
        ))

        let active = row(
            "codex-preview",
            .codex,
            task: "[hxddh/Pulse](https://github.com/hxddh/Pulse) Fix panel corners"
        )
        facts[active.key] = SessionFacts(
            lastWords: "Corners now follow the panel radius.",
            lastStep: SessionBook.Step(tool: "Bash", target: "swift test --filter Snapshot", ms: now - 15_000),
            turnStartMs: now - 9 * 60 * 1000,
            lastEventMs: now - 60 * 1000,
            activityMs: now - 15_000
        )

        var stalled = row("pi-preview", .pi, task: "Check the process detector", cwd: "", ageMinutes: 32)
        stalled.status = .running(stalled: true)

        let recent = row(
            "cursor-preview",
            .cursor,
            task: "Refine crowded tray alignment",
            cwd: "/Users/me/code/Design",
            live: false,
            ageMinutes: 4
        )

        var rows = [waiting, active, stalled, recent]
        if name != "compact" {
            let quiet = row(
                "opencode-preview",
                .opencode,
                task: "Audit settings copy",
                cwd: "/Users/me/code/Docs",
                live: false,
                ageMinutes: 6
            )
            let sub = row("claude-sub-preview", .claude, task: "Run collector fixtures", cwd: "/Users/me/code/Pulse")
            rows += [quiet, process(.copilot, pid: 4102), sub]
        }
        rows.sort { $0.rank < $1.rank }
        landFixture(rows, facts: facts, title: "\(rows.filter(\.isBlocked).count) · 8m")
    }

    /// The fixture's rows on screen, with the lamp, the tooltip and the
    /// counts the projection would give them, and their sessions' facts.
    private func landFixture(_ rows: [AgentRow], facts: [SessionKey: SessionFacts], title: String) {
        self.rows = rows
        fixtureFacts = facts
        let counts = TrayState.Counts(rows: rows)
        let rule = TrayState.lampRule(counts: counts)
        var snap = PulseSnapshot(counts: counts, projected: true)
        snap.lamp = Lamp(rule)
        snap.title = title
        snap.tooltip = TrayState.lampSentence(rule, lang: lang)
        snap.accessibilityLabel = snap.lamp.isGrey ? tr(rule.accessibilityKey) : snap.tooltip
        snapshot = snap
    }
}
