import Foundation
import AppKit
import Testing
import XCTest
@testable import PulseApp
@testable import PulseQA
@testable import PulseKit

// Tray: the row face, header, keys, order, lamp, detail page and copy.

// What a row says is pinned in `RowWordsTests` (below); the focus-honesty
// rule is here.

/// A folder that cannot be a workspace is never opened as one: the editor
/// drops to app precision.
final class BestEffortWorkspaceTests: XCTestCase {
    func testOnlyAnAbsoluteWorkspaceIsOpened() {
        let handle = LandingHandle(term: "vscode")
        let opened = LandingPlan.make(handle: handle, cwd: "/Users/me/my-project")
        XCTAssertEqual(opened.steps.first, LandingStep.openFolder(bundleIDs: HostAppKind.vsCode.bundleIDs, path: "/Users/me/my-project"))
        for cwd in ["", "relative/path", "/", "/tmp", "/private/tmp"] {
            let plan = LandingPlan.make(handle: handle, cwd: cwd)
            XCTAssertEqual(plan.steps, [.activateApp(bundleIDs: HostAppKind.vsCode.bundleIDs)], "\(cwd) is not a workspace")
        }
    }
}

/// The tray as values: the keyboard reducer, the frozen order, the header,
/// the one notice, the row's second line and where a banner click goes.
@Suite("Tray interaction")
struct TrayInteractionTests {
    let now: Int64 = 1_800_000_000_000
    let minute: Int64 = 60_000

    private func session(_ key: SessionKey) -> AgentRow {
        var row = AgentRow(key: key, status: .running(stalled: false))
        row.session = key.description
        row.task = "Fix the login test"
        row.cwd = "/Users/me/app"
        row.liveProcess = true
        return row
    }

    /// What a running session said a minute ago.
    private var facts: SessionFacts { SessionFacts(lastEventMs: now - minute) }

    private func blocked(_ key: SessionKey, ask: String = "Bash: npm test") -> AgentRow {
        var row = session(key)
        row.status = .needsYou(Block(kind: .permission, ask: ask, sinceMs: now - 4 * minute))
        return row
    }

    private let rows = [
        TrayKeys.Row(key: "a", blocked: true, canFocus: true),
        TrayKeys.Row(key: "b", blocked: false, canFocus: false),
        TrayKeys.Row(key: "c", blocked: false, canFocus: true),
    ]

    private func press(_ state: TrayKeys.State, _ keys: [TrayKeys.Key], rows: [TrayKeys.Row]? = nil) -> TrayKeys.Outcome {
        let on = rows ?? self.rows
        var outcome = TrayKeys.Outcome(state: state, effect: nil, handled: true)
        for key in keys {
            outcome = TrayKeys.reduce(outcome.state, key, rows: on)
        }
        return outcome
    }

    // MARK: - Keys: selection and go

    @Test func arrowsMoveTheSelectionAndStopAtTheEnds() {
        let down = press(TrayKeys.State(), [.down])
        #expect(down.state.selected == "a", "↓ with nothing selected takes the first row")
        let twice = press(down.state, [.down, .down, .down])
        #expect(twice.state.selected == "c", "the last row holds")
        let up = press(twice.state, [.up])
        #expect(up.state.selected == "b")
        let fromNothingUp = press(TrayKeys.State(), [.up])
        #expect(fromNothingUp.state.selected == "c", "↑ with nothing selected takes the last row")
    }

    @Test func returnGoesToTheTerminalWhenItCan() {
        let state = TrayKeys.State(selected: "a", detail: nil)
        let outcome = press(state, [.enter])
        #expect(outcome.effect == .focus("a"))
        #expect(outcome.state.detail == nil)
    }

    @Test func returnOpensTheDetailWhenThereIsNoHandle() {
        let state = TrayKeys.State(selected: "b", detail: nil)
        let outcome = press(state, [.enter])
        #expect(outcome.effect == nil)
        #expect(outcome.state.detail == "b")
    }

    @Test func rightAndSpaceOpenTheDetail() {
        let state = TrayKeys.State(selected: "c", detail: nil)
        let right = press(state, [.right])
        #expect(right.state.detail == "c")
        let space = press(state, [.space])
        #expect(space.state.detail == "c")
    }

    // MARK: - Keys: the detail page

    @Test func leftAndEscapeLeaveTheDetailAndKeepTheSelection() {
        let open = TrayKeys.State(selected: nil, detail: "b")
        let left = press(open, [.left])
        #expect(left.state.detail == nil)
        #expect(left.state.selected == "b")
        let escape = press(open, [.escape])
        #expect(escape.state.detail == nil)
        #expect(escape.effect == nil, "Esc in the detail goes back; it does not close the panel")
        #expect(escape.handled)
    }

    @Test func theDetailPageTakesCommandDAndReturn() {
        let open = TrayKeys.State(selected: "a", detail: "a")
        let dismiss = press(open, [.dismiss])
        #expect(dismiss.effect == .dismiss("a"))
        let go = press(open, [.enter])
        #expect(go.effect == .focus("a"))
    }

    @Test func dismissOnADetailThatIsNotAWaitDoesNothing() {
        let open = TrayKeys.State(selected: "b", detail: "b")
        let outcome = press(open, [.dismiss])
        #expect(outcome.effect == nil)
    }

    // MARK: - Keys: the list

    @Test func escapeOnTheListClosesTheTray() {
        let outcome = press(TrayKeys.State(selected: "a", detail: nil), [.escape])
        #expect(outcome.effect == .closeTray)
        let empty = press(TrayKeys.State(), [.escape], rows: [])
        #expect(empty.effect == .closeTray, "Esc works on an empty list too")
        let down = press(TrayKeys.State(), [.down], rows: [])
        #expect(down.state.selected == nil)
    }

    @Test func commandDActsOnTheSelectedRow() {
        let onWait = TrayKeys.State(selected: "a", detail: nil)
        let dismiss = press(onWait, [.dismiss])
        #expect(dismiss.effect == .dismiss("a"))

        let onRunning = TrayKeys.State(selected: "b", detail: nil)
        let notAWait = press(onRunning, [.dismiss])
        #expect(notAWait.effect == nil, "⌘D is not an ignore on a row that is not waiting")

        let nothingSelected = press(TrayKeys.State(), [.dismiss])
        #expect(nothingSelected.effect == nil)
    }

    @Test func commandKeysWorkEverywhere() {
        let detail = TrayKeys.State(selected: nil, detail: "a")
        let refresh = press(detail, [.refresh])
        #expect(refresh.effect == .refresh)
        let settings = press(TrayKeys.State(), [.settings])
        #expect(settings.effect == .openSettings)
        let quit = press(detail, [.quit])
        #expect(quit.effect == .quit)
    }

    /// ⌘W is the tray's: it closes the panel as Esc does on the list —
    /// left to the system it would reach `performClose:` on the borderless
    /// panel and beep.
    @Test func commandWClosesTheTray() {
        let event = TrayKeys.key(keyCode: 13, characters: "w", command: true)
        #expect(event == .close)
        let bareW = TrayKeys.key(keyCode: 13, characters: "w", command: false)
        #expect(bareW == nil, "a bare W is not the tray's")
        let list = press(TrayKeys.State(selected: "a", detail: nil), [.close])
        let escape = press(TrayKeys.State(selected: "a", detail: nil), [.escape])
        #expect(list.effect == .closeTray)
        #expect(list == escape, "on the list ⌘W is Esc")
        let empty = press(TrayKeys.State(), [.close], rows: [])
        #expect(empty.effect == .closeTray)
        let detail = press(TrayKeys.State(selected: "b", detail: "b"), [.close])
        #expect(detail.effect == .closeTray, "⌘W closes the tray from the detail page too")
        #expect(detail.handled)
    }

    @Test func aSelectionWhoseRowLeftMovesToTheFirstRow() {
        let gone = TrayKeys.State(selected: "zz", detail: nil)
        let moved = TrayKeys.normalize(gone, rows: rows)
        #expect(moved.selected == "a", "a selection whose row left moves to the first row")
        let none = TrayKeys.normalize(TrayKeys.State(), rows: rows)
        #expect(none.selected == nil, "no selection: nothing is invented")
    }

    /// A bare letter is not the tray's: the tray opens with a row selected,
    /// and a bare D must never ignore a wait.
    @Test func eventsBecomeKeys() {
        let esc = TrayKeys.key(keyCode: 53, characters: "\u{1b}", command: false)
        #expect(esc == .escape)
        let refresh = TrayKeys.key(keyCode: 15, characters: "r", command: true)
        #expect(refresh == .refresh)
        let copy = TrayKeys.key(keyCode: 8, characters: "c", command: true)
        #expect(copy == nil, "⌘C stays the system's")
        let dismiss = TrayKeys.key(keyCode: 2, characters: "d", command: true)
        #expect(dismiss == .dismiss)
        let dismissByDelete = TrayKeys.key(keyCode: 51, characters: "\u{7f}", command: true)
        #expect(dismissByDelete == .dismiss)
        let commandM = TrayKeys.key(keyCode: 46, characters: "m", command: true)
        #expect(commandM == nil, "⌘M is not the tray's")
        let bareD = TrayKeys.key(keyCode: 2, characters: "d", command: false)
        #expect(bareD == nil, "a bare D is never a dismiss")
        let backspace = TrayKeys.key(keyCode: 51, characters: "\u{7f}", command: false)
        #expect(backspace == nil)
        let space = TrayKeys.key(keyCode: 49, characters: " ", command: false)
        #expect(space == .space)
    }

    // MARK: - The frozen order

    @Test func theOrderHoldsWhileTheTrayIsOpen() {
        let a = session("a"), b = session("b"), c = session("c")
        let frozen: [SessionKey] = ["a", "b", "c"]
        // The builder now wants c first (it became blocked): the open tray
        // keeps the order it opened with.
        let arranged = TrayOrder.arrange([c, a, b], frozen: frozen)
        let keys = arranged.map { $0.key }
        #expect(keys == ["a", "b", "c"])
    }

    @Test func newcomersAppendAndLeaversDisappear() {
        let a = session("a"), c = session("c"), d = session("d"), e = session("e")
        let arranged = TrayOrder.arrange([e, c, d, a], frozen: ["a", "b", "c"])
        let keys = arranged.map { $0.key }
        #expect(keys == ["a", "c", "e", "d"], "b left; e and d came, in the order they came")
        let extended = TrayOrder.extend(["a", "b", "c"], with: [e, c, d, a])
        #expect(extended == ["a", "b", "c", "e", "d"])
        let again = TrayOrder.arrange([d, e, a, c], frozen: extended)
        let stable = again.map { $0.key }
        #expect(stable == ["a", "c", "e", "d"], "a newcomer keeps the place it was given")
    }

    /// A new wait sorting to the top while the tray is open is appended:
    /// it never pushes a row — possibly the one under the pointer — out of
    /// its place.
    @Test func aNewWaitWhileOpenIsAppendedAndPushesNothingOut() {
        let shown = (0..<12).map { session(SessionKey(.claude, "r\($0)")) }
        let frozen = shown.map { $0.key }
        let wait = blocked("new-wait")
        // The projection now puts the wait first.
        let all = [wait] + shown
        let listed = TrayOrder.openList(all: all, pinned: Set(frozen), frozen: frozen)
        let keys = listed.map { $0.key }
        #expect(keys == frozen + ["new-wait"], "every row shown stays, in place; the wait is appended")
    }

    @Test func theOpenListDropsRowsThatLeftAndAppendsNewcomers() {
        let a = session("a"), b = session("b"), c = session("c"), d = session("d"), e = session("e")
        let listed = TrayOrder.openList(all: [c, a, d], pinned: ["a", "b", "c"], frozen: ["a", "b", "c"])
        let keys = listed.map { $0.key }
        #expect(keys == ["a", "c", "d"], "b left the scan; d is new")
        let many = TrayOrder.openList(all: [e, d, a, b, c], pinned: ["a", "b", "c"], frozen: ["a", "b", "c", "e", "d"])
        let manyKeys = many.map { $0.key }
        #expect(manyKeys == ["a", "b", "c", "e", "d"], "no cap: every newcomer is listed, after the rows already shown")
        let fresh = TrayOrder.openList(all: [a, b], pinned: [], frozen: [])
        let freshKeys = fresh.map { $0.key }
        #expect(freshKeys == ["a", "b"], "nothing pinned: the projection's order")
    }

    // MARK: - The header

    @Test func theHeaderCountsWhatMattersInTone() {
        var stalled = session("s")
        stalled.status = .running(stalled: true)
        var turn = session("t")
        turn.status = .yourTurn(sinceMs: now - minute)
        let model = TrayHeaderModel.make(counts: TrayState.Counts(rows: [blocked("w1"), blocked("w2"), session("r"), stalled, turn]), lang: .en)
        let labels = model.counts.map { "\($0.count) \($0.label)" }
        #expect(labels == ["2 need you", "1 running", "1 quiet", "1 done"])
        let tones = model.counts.map { $0.tone }
        #expect(tones == [Lamp.waiting, .running, .stalled, .done])
    }

    @Test func oneWaitIsSingular() {
        let model = TrayHeaderModel.make(counts: TrayState.Counts(rows: [blocked("w")]), lang: .en)
        let labels = model.counts.map { $0.label }
        #expect(labels == [L10n.t(.waiting1, .en)])
    }

    @Test func anEmptyHeaderSaysWhatIsTrue() {
        let none = TrayHeaderModel.make(counts: TrayState.Counts(rows: []), lang: .en)
        #expect(none.counts.isEmpty)
        #expect(none.title == L10n.t(.noAgents, .en))
        var process = AgentRow(key: .process(.codex, pid: 1))
        process.status = .processOnly
        let grey = TrayHeaderModel.make(counts: TrayState.Counts(rows: [process]), lang: .zh)
        #expect(grey.title == "1 " + L10n.t(.processOnlyN, .zh))
    }

    // MARK: - The one notice

    private func notice(
        authorized: Bool? = true, banner: Bool = false,
        unconnected: [AgentID] = [], failure: String = "", connected: [AgentID]? = nil
    ) -> TrayNoticeModel? {
        TrayNoticeModel.pick(TrayNoticeModel.Input(
            lang: .en, notifyAuthorized: authorized,
            bannerFailed: banner, unconnected: unconnected, installFailure: failure, justConnected: connected
        ))
    }

    @Test func atMostOneNoticeInItsOrder() {
        let all = notice(authorized: false, banner: true, unconnected: [.claude])
        #expect(all?.kind == .setup, "connecting comes before notifications")
        #expect(all?.action == .connect)
        let followUp = notice(authorized: false, unconnected: [.opencode], connected: [.claude])
        #expect(followUp?.kind == .setupDone)
        #expect(followUp?.action == .dismissSetup)
        let denied = notice(authorized: false, banner: true)
        #expect(denied?.kind == .notificationsDenied)
        #expect(denied?.action == .openNotificationSettings)
        let notAsked = notice(authorized: nil)
        #expect(notAsked?.kind == .notificationsOff)
        #expect(notAsked?.action == .enableNotifications)
        let failed = notice(authorized: false, failure: "OpenCode: broken")
        #expect(failed?.kind == .setupFailed, "a failed install comes before notifications")
        #expect(failed?.action == .openHooksSettings)
        #expect(failed?.text == "OpenCode: broken")
        let unconnectedFirst = notice(unconnected: [.claude], failure: "OpenCode: broken")
        #expect(unconnectedFirst?.kind == .setup, "agents that can still connect are offered first")
        let banner = notice(banner: true)
        #expect(banner?.kind == .bannerFailed)
        #expect(notice() == nil)
    }

    @Test func theSetupCardNamesTheAgentsAndItsRemainingSteps() {
        let card = notice(unconnected: [.claude, .codex])
        #expect(card?.text == String(format: L10n.t(.setupFound, .en), "Claude, Codex"))
        #expect(card?.steps.isEmpty == true)
        let codex = notice(connected: [.claude, .codex])
        #expect(codex?.steps == [L10n.t(.setupStepCodex, .en), L10n.t(.setupStepRestart, .en)])
        let claudeOnly = notice(connected: [.claude])
        #expect(claudeOnly?.steps == [L10n.t(.setupStepRestart, .en)], "the Codex step only when Codex was connected")
    }

    // MARK: - The row's second line

    @Test func onlyABlockedOrOrangeRowHasASecondLine() {
        let said = facts
        let face = { (row: AgentRow) in TrayRowModel.make(TrayRowModel.Input(row: row, facts: said, lang: .en, nowMs: now)) }
        let waiting = face(blocked("w", ask: "Allow npm test?"))
        #expect(waiting.secondLine == TrayRowModel.SecondLine(kind: .ask, text: "Allow npm test?"))
        let running = face(session("r"))
        #expect(running.secondLine == nil)
        var stalledRow = session("s")
        stalledRow.status = .running(stalled: true)
        let stalled = face(stalledRow)
        #expect(stalled.secondLine?.kind == .warning)
        var failingRow = session("f")
        failingRow.status = .recent(.atPrompt)
        let failing = TrayRowModel.make(TrayRowModel.Input(row: failingRow, facts: SessionFacts(lastError: "npm ERR!"), lang: .en, nowMs: now))
        #expect(failing.secondLine == nil, "an error is a detail-page fact, not an orange row")
        var turnRow = session("t")
        turnRow.status = .yourTurn(sinceMs: now)
        let turn = face(turnRow)
        #expect(turn.secondLine == nil)
        #expect(turn.turnLabel == L10n.t(.yourTurn, .en))
    }

    @Test func aWaitingRowShowsOnlyTheWaitAge() {
        let model = TrayRowModel.make(TrayRowModel.Input(row: blocked("w"), facts: facts, lang: .en, nowMs: now))
        #expect(model.age == "4m")
        let running = TrayRowModel.make(TrayRowModel.Input(row: session("r"), facts: facts, lang: .en, nowMs: now))
        #expect(running.age == String(format: L10n.t(.agoFormat, .en), "1m"))
    }

    // MARK: - Banner clicks

    @Test func aBannerClickGoesToTheTerminalAndNowhereElse() {
        #expect(BannerRoute.decide(target: "claude|a", focused: true) == .terminal)
        #expect(BannerRoute.decide(target: "claude|a", focused: false) == .detail("claude|a"))
        #expect(BannerRoute.decide(target: nil, focused: false) == .tray)
    }

    @MainActor
    @Test func aBannerForARowWithNoHandleOpensItsDetail() throws {
        let store = StatusStore()
        store.installPreviewFixture("status-waiting")
        let firstBlocked = store.rows.first { $0.isBlocked }
        let row = try #require(firstBlocked)
        _ = store.takePendingReveal()
        store.focusAgent(idRaw: row.agent.rawValue, session: row.session, rowKey: row.key.description)
        let reveal = store.takePendingReveal()
        #expect(reveal?.key == row.key)
        #expect(reveal?.detail == true)
        let again = store.takePendingReveal()
        #expect(again == nil, "a reveal is taken once")
    }

    @MainActor
    @Test func aRevealForARowThatIsGoneIsDropped() {
        let store = StatusStore()
        store.installPreviewFixture("status-waiting")
        let ui = TrayUI(store: store)
        ui.open()
        store.requestTrayReveal(key: "gone|nowhere", detail: true)
        ui.applyPendingReveal()
        #expect(ui.keys.detail == nil)
        #expect(store.pendingReveal?.key == nil)
    }

    @MainActor
    @Test func aRevealWhileADetailIsOpenIsApplied() throws {
        let store = StatusStore()
        store.installPreviewFixture("waiting")
        let ui = TrayUI(store: store)
        ui.open()
        let rows = store.rows
        try #require(rows.count >= 2)
        ui.showDetail(rows[0].key)
        store.requestTrayReveal(key: rows[1].key, detail: true)
        ui.applyPendingReveal()
        #expect(ui.keys.detail == rows[1].key)
        #expect(ui.keys.selected == rows[1].key)
    }

    /// One gesture — a menu-bar click and a reopen (Spotlight, Raycast)
    /// open the same way, on the oldest wait.
    @MainActor
    @Test func everyOpenSelectsTheOldestWait() {
        let store = StatusStore()
        store.installPreviewFixture("waiting")
        let ui = TrayUI(store: store)
        ui.open()
        let oldest = ui.displayRows.filter(\.isBlocked).min { ($0.wait?.sinceMs ?? 0) < ($1.wait?.sinceMs ?? 0) }
        #expect(oldest != nil)
        #expect(ui.keys.selected == oldest?.key)
    }

    /// A fresh glance selects the first row, so the projection's order is
    /// what makes it the oldest wait: waits first, the oldest first, an
    /// unknown clock last, then the rest.
    @Test func theProjectionListsTheOldestWaitFirst() {
        func blocked(_ key: SessionKey, since: Int64) -> AgentRow {
            AgentRow(key: key, status: .needsYou(Block(kind: .permission, sinceMs: since)))
        }
        let running = AgentRow(key: "codex|run", status: .running(stalled: false))
        let rows = [running, blocked("new", since: 9_000), blocked("unknown", since: 0), blocked("old", since: 1_000)]
        let order = TrayState.assemble(rows: rows, context: .init(nowMs: 10_000)).rows.map(\.key)
        #expect(order == ["old", "new", "unknown", "codex|run"])
        let onlyUnknown = TrayState.assemble(rows: [running, blocked("unknown", since: 0)], context: .init(nowMs: 10_000)).rows.first?.key
        #expect(onlyUnknown == "unknown")
    }

    // MARK: - Clicks and the pointer

    /// A click on the row's body goes; the "›" column opens the detail; an
    /// ⌥-click anywhere opens the detail.
    @Test func aClickGoesTheChevronAndAnOptionClickOpenTheDetail() {
        let body = TrayRowModel.clickAction(zone: .body, option: false)
        #expect(body == .primary)
        let chevron = TrayRowModel.clickAction(zone: .chevron, option: false)
        #expect(chevron == .details)
        let optionBody = TrayRowModel.clickAction(zone: .body, option: true)
        #expect(optionBody == .details, "⌥-click on the body is Details, not Go")
        let optionChevron = TrayRowModel.clickAction(zone: .chevron, option: true)
        #expect(optionChevron == .details)
    }

    /// Go on a row with no landing plan opens its detail — the click always
    /// reaches something real.
    @MainActor
    @Test func goWithoutAHandleOpensTheDetail() {
        let store = StatusStore()
        let row = session("no-handle")
        store.rows = [row]
        let ui = TrayUI(store: store)
        #expect(!row.canFocusTerminal)
        ui.send(TrayRowModel.Action.primary, row: row)
        #expect(ui.keys.detail == "no-handle")
    }

    /// The pointer entering a row selects it — one highlight; the keyboard
    /// moves the same selection, and only a keyboard move scrolls.
    @MainActor
    @Test func thePointerSelectsTheRowItEnters() throws {
        let store = StatusStore()
        store.installPreviewFixture("waiting")
        let ui = TrayUI(store: store)
        ui.open(pointer: CGPoint(x: 10, y: 10))
        let rows = ui.displayRows
        try #require(rows.count >= 2)
        let first = ui.keys.selected
        ui.hover(rows[1].key, at: CGPoint(x: 10, y: 10))
        #expect(ui.keys.selected == first, "the list appeared under a still pointer: nothing moves")
        ui.hover(rows[1].key, at: CGPoint(x: 12, y: 40))
        #expect(ui.keys.selected == rows[1].key)
        #expect(ui.pointerSelection == rows[1].key, "the list does not scroll to a pointer's selection")
        _ = ui.handle(.up)
        #expect(ui.keys.selected == rows[0].key, "the keyboard moves the same selection")
        #expect(ui.pointerSelection == nil)
        ui.hover(rows[1].key, at: CGPoint(x: 12, y: 40))
        #expect(ui.keys.selected == rows[0].key, "rows scrolled under a still pointer do not take the selection")
        ui.showDetail(rows[0].key)
        ui.hover(rows[1].key, at: CGPoint(x: 30, y: 60))
        #expect(ui.keys.selected == rows[0].key, "no row is under the pointer on the detail page")
    }

    /// The keys the row's click model leans on: ↩ goes, → and Space open
    /// the detail, ← and Esc come back from it.
    @Test func theKeysMatchTheClicks() {
        let go = press(TrayKeys.State(selected: "a", detail: nil), [.enter])
        #expect(go.effect == .focus("a"))
        for key in [TrayKeys.Key.right, .space] {
            let details = press(TrayKeys.State(selected: "a", detail: nil), [key])
            #expect(details.state.detail == "a")
        }
        for key in [TrayKeys.Key.left, .escape] {
            let back = press(TrayKeys.State(selected: "a", detail: "a"), [key])
            #expect(back.state.detail == nil)
            #expect(back.state.selected == "a")
        }
    }
}

/// The tray opens on "who needs me", never on the last visit's rummaging.
/// EXPERIENCE §4: "展开状态不持久化". The popover's view is built once, so
/// nothing resets `@State` on its own: every open gives the tray a new
/// identity.
final class TrayGlanceResetTests: XCTestCase {
    @MainActor
    func testEachOpenGivesTheTrayANewIdentity() {
        let store = StatusStore()
        let ui = TrayUI(store: store)
        let atLaunch = ui.generation
        ui.open()
        let firstOpen = ui.generation
        ui.open()
        let secondOpen = ui.generation
        XCTAssertNotEqual(atLaunch, firstOpen)
        XCTAssertNotEqual(firstOpen, secondOpen, "every open discards the previous view state")
        _ = TrayView(store: store, ui: ui)
    }
}

final class StatusLampTests: XCTestCase {
    /// Red, green and orange keep their colour; a grey lamp — idle or
    /// process only — is a template the menu bar colours like its
    /// neighbours.
    func testStatusBarLampsKeepTheirStateColors() {
        for lamp in Lamp.allCases {
            XCTAssertEqual(lamp.statusBarImage.isTemplate, lamp.isGrey, "\(lamp): only grey follows the menu bar")
        }
        XCTAssertTrue(Lamp.processOnly.isGrey)
        XCTAssertTrue(Lamp.done.isGrey)
        // Done (ring + check) is visually distinct from idle (hollow ring).
        XCTAssertNotEqual(Lamp.done.statusBarImage.tiffRepresentation, Lamp.idle.statusBarImage.tiffRepresentation)

        let waiting = Lamp.waiting.nsColor.usingColorSpace(.deviceRGB)!
        let running = Lamp.running.nsColor.usingColorSpace(.deviceRGB)!
        let stalled = Lamp.stalled.nsColor.usingColorSpace(.deviceRGB)!
        XCTAssertGreaterThan(waiting.redComponent, waiting.greenComponent)
        XCTAssertGreaterThan(running.greenComponent, running.redComponent)
        XCTAssertGreaterThan(stalled.redComponent, stalled.blueComponent)
        XCTAssertGreaterThan(stalled.greenComponent, stalled.blueComponent)
    }
}

/// VoiceOver must speak the interface language, not English.
final class AccessibilityLocalizationTests: XCTestCase {
    func testGlanceStatesHaveDistinctLocalizedLabels() {
        for lamp in Lamp.allCases {
            let en = L10n.t(lamp.accessibilityKey, .en)
            let zh = L10n.t(lamp.accessibilityKey, .zh)
            XCTAssertFalse(en.isEmpty)
            XCTAssertFalse(zh.isEmpty)
            XCTAssertNotEqual(en, zh, "\(lamp) was not translated")
        }
    }

    func testSnapshotCarriesTheResolvedLabelSoTheViewNeedsNoLanguage() {
        let ctx = TrayState.Context(nowMs: 1_700_000_000_000, lang: .zh)
        let result = TrayState.assemble(rows: [], context: ctx)
        XCTAssertEqual(result.snapshot.accessibilityLabel, L10n.t(.a11yIdle, .zh))
    }

    func testStatusBarIconsKeepTheirTrafficLightColourAcrossAppearances() throws {
        let appearances: [NSAppearance.Name] = [
            .aqua,
            .darkAqua,
            .accessibilityHighContrastAqua,
            .accessibilityHighContrastDarkAqua,
        ]
        for appearanceName in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            var rgba: Set<String> = []
            var visible: [Lamp: Int] = [:]
            appearance.performAsCurrentDrawingAppearance {
                for glance in [Lamp.idle, .running, .stalled, .waiting] {
                    var pixels = 0
                    if let bitmap = glance.statusBarImage.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) {
                        for y in 0..<bitmap.pixelsHigh {
                            for x in 0..<bitmap.pixelsWide
                            where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.08 {
                                pixels += 1
                            }
                        }
                    }
                    visible[glance] = pixels
                    let color = glance.nsColor.usingColorSpace(.deviceRGB) ?? glance.nsColor
                    rgba.insert(String(
                        format: "%.3f,%.3f,%.3f,%.3f",
                        color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent
                    ))
                }
            }
            XCTAssertEqual(visible.count, 4)
            for (glance, pixels) in visible {
                XCTAssertGreaterThan(pixels, 8, "\(glance) disappeared in \(appearanceName.rawValue)")
            }
            XCTAssertEqual(rgba.count, 4, "red, green, grey and orange merged in \(appearanceName.rawValue)")
        }
    }
}

/// Landing: the handle decides, the plan says how precisely, and the
/// label never promises more than the plan.
@Suite("Landing plan")
struct LandingPlanTests {
    @Test func aTmuxPaneLandsExactlyWithoutAutomation() {
        let handle = LandingHandle("tmux:%3;tmuxsock:/private/tmp/tmux-501/default;iterm:w0t1p0:ABCD;tty:/dev/ttys004;term:tmux;app:com.googlecode.iterm2")
        #expect(handle.tmuxPane == "%3")
        #expect(handle.tmuxSocket == "/private/tmp/tmux-501/default")
        #expect(handle.tty == "ttys004")
        let plan = LandingPlan.make(handle: handle, cwd: "/Users/me/app")
        #expect(plan.steps == [
            .tmuxPane(pane: "%3", socket: "/private/tmp/tmux-501/default", hostBundleIDs: ["com.googlecode.iterm2"]),
            .activateApp(bundleIDs: ["com.googlecode.iterm2"]),
        ], "inside tmux the pane is the handle; the tty and iTerm id are the server's")
        #expect(plan.precision == .exact)
        #expect(LandingPlan.tmuxArguments(pane: "%3", socket: "/s") == [
            "-S", "/s",
            "switch-client", "-t", "%3", ";",
            "select-window", "-t", "%3", ";",
            "select-pane", "-t", "%3", ";",
            "display-message", "-p", "-t", "%3", "#{session_id}",
        ])
        #expect(LandingPlan.tmuxArguments(pane: "%3", socket: "").first == "switch-client")
    }

    @Test func anITermSessionIsSelectedByItsUniqueID() {
        let handle = LandingHandle("iterm:w0t1p0:9F1C-UUID;tty:/dev/ttys007;term:iTerm.app")
        #expect(handle.itermUniqueID == "9F1C-UUID")
        let plan = LandingPlan.make(handle: handle, cwd: "/Users/me/app")
        #expect(plan.steps == [
            .iTermSession(uniqueID: "9F1C-UUID"),
            .ttyTab(tty: "ttys007"),
            .activateApp(bundleIDs: [LandingPlan.iTermBundleID]),
        ])
        #expect(plan.precision == .exact)
    }

    @Test func aTerminalTabIsFoundByItsTTY() {
        let plan = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys001;term:Apple_Terminal"), cwd: "")
        #expect(plan.steps == [.ttyTab(tty: "ttys001"), .activateApp(bundleIDs: [LandingPlan.terminalBundleID])])
        #expect(plan.precision == .exact)
    }

    /// Ghostty 1.4+ names each terminal's tty in its AppleScript
    /// dictionary: the session's tty finds its split; an older Ghostty
    /// finds nothing and the app comes forward.
    @Test func ghosttyLandsOnTheTerminalWithTheSessionsTTY() {
        let plan = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys002;term:ghostty"), cwd: "/Users/me/app")
        #expect(plan.steps == [.ghosttyTTY(tty: "ttys002"), .activateApp(bundleIDs: [LandingPlan.ghosttyBundleID])])
        #expect(plan.precision == .exact)
        #expect(LandingPlan.make(handle: LandingHandle("term:ghostty"), cwd: "").steps
                == [.activateApp(bundleIDs: [LandingPlan.ghosttyBundleID])], "no tty, nothing to match")
        let inTmux = LandingPlan.make(handle: LandingHandle("tmux:%2;tty:/dev/ttys009;term:ghostty"), cwd: "")
        #expect(inTmux.steps.first == .tmuxPane(pane: "%2", socket: "", hostBundleIDs: [LandingPlan.ghosttyBundleID]),
                "inside tmux the tty is the pane's: tmux finds it")
        let script = TerminalFocus.ghosttyTerminalScript(tty: "ttys002")
        #expect(script.contains("tell application id \"com.mitchellh.ghostty\""))
        #expect(script.contains("focus t"))
        let match = script.range(of: "focus t")
        let act = script.range(of: "activate")
        #expect(match != nil && act != nil && match!.lowerBound < act!.lowerBound, "activate only after a match")
        #expect(!TerminalFocus.ghosttyTerminalScript(tty: "x\" & quit").contains("x\" & quit"), "a tty cannot break out of its string")
    }

    /// Warp puts its own link to the pane in the shell (`WARP_FOCUS_URL`):
    /// only a link of Warp's exact shape is kept, and only Warp's.
    @Test func warpLandsOnThePaneByItsOwnLink() {
        let url = "warp://session/7c9e6679742540de944be07fc1f90ae7"
        let plan = LandingPlan.make(handle: LandingHandle("warpurl:\(url);tty:/dev/ttys003;term:WarpTerminal"), cwd: "")
        #expect(plan.steps.first == .warpSession(url: url))
        #expect(plan.precision == .exact)
        #expect(LandingPlan.isWarpFocusURL("warppreview://session/7c9e6679-7425-40de-944b-e07fc1f90ae7"))
        for bad in ["https://evil.example/session/7c9e6679742540de", "warp://action/new_tab", "warp://session/../../etc",
                    "file:///Applications/Warp.app", "warp://session/abc", ""] {
            #expect(!LandingPlan.isWarpFocusURL(bad), "\(bad)")
        }
        let other = LandingPlan.make(handle: LandingHandle("warpurl:\(url);term:ghostty"), cwd: "")
        #expect(!other.steps.contains(.warpSession(url: url)), "a link inherited into another terminal is not that terminal's")
        let env = HookLanding.handles(environment: ["WARP_FOCUS_URL": url, "TERM_PROGRAM": "WarpTerminal"], tty: "/dev/ttys003")
        #expect(env.contains("warpurl:" + url))
        #expect(!HookLanding.handles(environment: ["WARP_FOCUS_URL": "https://x.example"], tty: nil).contains("warpurl"))
    }

    @Test func anEditorTerminalOpensTheFolderInThatEditor() {
        let vscode = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys005;term:vscode"), cwd: "/Users/me/app", pid: 812)
        #expect(vscode.steps == [
            .openFolder(bundleIDs: HostAppKind.vsCode.bundleIDs, path: "/Users/me/app"),
            .activateApp(bundleIDs: HostAppKind.vsCode.bundleIDs),
            .activateOwner(pid: 812),
        ])
        #expect(vscode.precision == .window, "the editor brings forward the folder's window, not the terminal panel")
        let cursor = LandingPlan.make(
            handle: LandingHandle("term:vscode;app:com.todesktop.230313mzl4w4u92"), cwd: "/Users/me/app"
        )
        #expect(cursor.steps.first == LandingStep.openFolder(bundleIDs: HostAppKind.cursor.bundleIDs, path: "/Users/me/app"), "Cursor also says vscode")
    }

    @Test func anEmptyHandleFallsBackToTheProcessOwnerOrNothing() {
        #expect(LandingPlan.make(handle: LandingHandle(""), cwd: "/Users/me/app").isEmpty)
        #expect(LandingPlan.make(handle: LandingHandle(), cwd: "").precision == nil)
        let process = LandingPlan.make(handle: LandingHandle(), cwd: "/Users/me/app", pid: 4312)
        #expect(process.steps == [.activateOwner(pid: 4312)])
        #expect(process.precision == .app)
        let ide = LandingPlan.make(handle: LandingHandle(), cwd: "/Users/me/app", pid: 4312, hostApp: .zed)
        #expect(ide.steps.first == LandingStep.openFolder(bundleIDs: HostAppKind.zed.bundleIDs, path: "/Users/me/app"))
    }

    /// No setting gates the scripted steps: an iTerm session and a bare
    /// tty are always tried, and macOS's own Automation prompt is the
    /// consent. A placeholder tty is no handle.
    @Test func theScriptedStepsAreAlwaysPlanned() {
        let iterm = LandingPlan.make(handle: LandingHandle("iterm:w0t1p0:ABCD;tty:/dev/ttys007;term:iTerm.app"), cwd: "")
        #expect(iterm.steps.first == .iTermSession(uniqueID: "ABCD"))
        #expect(iterm.precision == .exact)
        let terminal = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys001"), cwd: "")
        #expect(terminal.steps == [.ttyTab(tty: "ttys001")], "a bare tty is searched in Terminal and iTerm")
        for placeholder in ["tty:?", "tty:??", "tty:-"] {
            #expect(LandingPlan.make(handle: LandingHandle(placeholder), cwd: "").isEmpty, "\(placeholder)")
        }
    }

    /// WezTerm's pane through its own CLI, from the running app's bundle,
    /// with the GUI's socket; then the app. A pane id that is not digits,
    /// or one another terminal's shell inherited, is no handle.
    @Test func aWezTermPaneLandsExactlyThroughItsCLI() {
        let socket = "/Users/me/.local/share/wezterm/gui-sock-4412"
        let handle = LandingHandle("wezterm:3;weztermsock:\(socket);tty:/dev/ttys004;term:WezTerm")
        #expect(handle.weztermPane == "3")
        #expect(handle.weztermSocket == socket)
        let plan = LandingPlan.make(handle: handle, cwd: "/Users/me/app", pid: 812)
        #expect(plan.steps == [
            .weztermPane(pane: "3", socket: socket),
            .activateApp(bundleIDs: [LandingPlan.weztermBundleID]),
            .activateOwner(pid: 812),
        ], "no tab search: WezTerm is not Terminal or iTerm")
        #expect(plan.precision == .exact)

        let relative = LandingPlan.make(handle: LandingHandle("wezterm:3;weztermsock:gui-sock;term:WezTerm"), cwd: "")
        #expect(relative.steps.first == .weztermPane(pane: "3", socket: ""), "a socket that is not a path is left to the CLI")
        for bad in ["wezterm:3x;term:WezTerm", "wezterm:-1;term:WezTerm", "wezterm:3;term:iTerm.app"] {
            let steps = LandingPlan.make(handle: LandingHandle(bad), cwd: "").steps
            let tried = steps.contains { if case .weztermPane = $0 { return true } else { return false } }
            #expect(!tried, "\(bad)")
        }
        let untitled = LandingPlan.make(handle: LandingHandle("wezterm:7"), cwd: "")
        #expect(untitled.steps == [.weztermPane(pane: "7", socket: ""), .activateApp(bundleIDs: [LandingPlan.weztermBundleID])])
    }

    @Test func theWezTermCommandComesFromTheAppBundle() {
        let bundle = "/Applications/WezTerm.app"
        let command = LandingPlan.weztermCommand(bundlePath: bundle, pane: "3", socket: "/s/gui-sock-1")
        #expect(command?.executable == "/Applications/WezTerm.app/Contents/MacOS/wezterm")
        #expect(command?.arguments == ["cli", "--no-auto-start", "activate-pane", "--pane-id", "3"])
        let base = ["HOME": "/Users/me", "WEZTERM_PANE": "9", "WEZTERM_UNIX_SOCKET": "/old"]
        let environment = command?.environment(over: base) ?? [:]
        #expect(environment == ["HOME": "/Users/me", "WEZTERM_UNIX_SOCKET": "/s/gui-sock-1"])
        let bare = LandingPlan.weztermCommand(bundlePath: bundle, pane: "3", socket: "")
        #expect(bare?.environment(over: base) == ["HOME": "/Users/me"], "Pulse's own pane or socket is never inherited")
        #expect(LandingPlan.weztermCommand(bundlePath: bundle, pane: "3 --x", socket: "") == nil)
        #expect(LandingPlan.weztermCommand(bundlePath: "WezTerm.app", pane: "3", socket: "") == nil)
    }

    /// kitty's window through its remote control — only when it listens on
    /// a unix socket (`listen_on`): without one, or on `tcp:`, the app.
    @Test func aKittyWindowLandsExactlyOnlyWithRemoteControl() {
        let handle = LandingHandle("kitty:5;kittysock:unix:/tmp/kitty-501;tty:/dev/ttys003;app:net.kovidgoyal.kitty")
        #expect(handle.kittyWindow == "5")
        #expect(handle.kittyListenOn == "unix:/tmp/kitty-501")
        let plan = LandingPlan.make(handle: handle, cwd: "")
        #expect(plan.steps == [
            .kittyWindow(window: "5", listenOn: "unix:/tmp/kitty-501"),
            .activateApp(bundleIDs: [LandingPlan.kittyBundleID]),
        ])
        #expect(plan.precision == .exact)

        let noRemote = LandingPlan.make(handle: LandingHandle("kitty:5;tty:/dev/ttys003"), cwd: "")
        #expect(noRemote.steps == [.activateApp(bundleIDs: [LandingPlan.kittyBundleID])], "kitty sets no TERM_PROGRAM: its window id names it")
        #expect(noRemote.precision == .app)
        for listen in ["tcp:localhost:12488", "unix:@kitty", "fd:3", "unix:relative"] {
            let steps = LandingPlan.make(handle: LandingHandle("kitty:5;kittysock:\(listen)"), cwd: "").steps
            #expect(steps == [.activateApp(bundleIDs: [LandingPlan.kittyBundleID])], "\(listen)")
        }
        #expect(LandingPlan.make(handle: LandingHandle("kitty:5;kittysock:unix:/tmp/k;term:ghostty"), cwd: "").steps
            == [.activateApp(bundleIDs: ["com.mitchellh.ghostty"])], "a kitty id inherited into Ghostty is not Ghostty's")
    }

    @Test func theKittyCommandsPreferKittenInTheAppBundle() {
        let commands = LandingPlan.kittyCommands(bundlePath: "/Applications/kitty.app", window: "5", listenOn: "unix:/tmp/kitty-501")
        let programs = commands.map { $0.executable }
        #expect(programs == ["/Applications/kitty.app/Contents/MacOS/kitten", "/Applications/kitty.app/Contents/MacOS/kitty"])
        let arguments = commands.first?.arguments ?? []
        #expect(arguments == ["@", "--to", "unix:/tmp/kitty-501", "focus-window", "--match", "id:5"])
        let environment = commands.first?.environment(over: ["KITTY_WINDOW_ID": "1", "KITTY_LISTEN_ON": "unix:/x", "HOME": "/h"]) ?? [:]
        #expect(environment == ["HOME": "/h"])
        #expect(LandingPlan.kittyCommands(bundlePath: "/Applications/kitty.app", window: "5", listenOn: "tcp:h:1").isEmpty)
        #expect(LandingPlan.kittyCommands(bundlePath: "/Applications/kitty.app", window: "id:5", listenOn: "unix:/k").isEmpty)
    }

    /// Zellij's pane in its session, then the terminal its environment
    /// names; inside Zellij the tty and iTerm id are the session's, not the
    /// pane's. With no terminal to bring forward the pane is no landing.
    @Test func aZellijPaneLandsExactlyThenItsTerminal() {
        let handle = LandingHandle("zellij:2;zellijsession:pretentious-cat;iterm:w0t1p0:AB;tty:/dev/ttys009;term:iTerm.app")
        #expect(handle.zellijPane == "2")
        #expect(handle.zellijSession == "pretentious-cat")
        let plan = LandingPlan.make(handle: handle, cwd: "")
        #expect(plan.steps == [
            .zellijPane(session: "pretentious-cat", pane: "2", hostBundleIDs: [LandingPlan.iTermBundleID], itermUniqueID: "AB"),
            .activateApp(bundleIDs: [LandingPlan.iTermBundleID]),
        ])
        #expect(plan.precision == .exact)
        #expect(LandingPlan.zellijArguments(session: "pretentious-cat", pane: "2")
            == ["--session", "pretentious-cat", "action", "focus-pane-id", "2"])
        #expect(LandingPlan.make(handle: LandingHandle("zellij:2;zellijsession:s;tty:/dev/ttys009"), cwd: "").isEmpty,
                "no terminal app known: nothing a click could bring forward")
        for bad in ["zellij:2;zellijsession:--help;term:iTerm.app", "zellij:2;zellijsession:a b;term:iTerm.app", "zellij:x;zellijsession:s;term:iTerm.app"] {
            let steps = LandingPlan.make(handle: LandingHandle(bad), cwd: "").steps
            let tried = steps.contains { if case .zellijPane = $0 { return true } else { return false } }
            #expect(!tried, "\(bad)")
        }
    }

    /// Inside tmux the pane is the handle, whatever terminal hosts it.
    @Test func tmuxStillWinsOverATerminalsOwnPane() {
        let plan = LandingPlan.make(handle: LandingHandle("tmux:%1;wezterm:3;kitty:5;kittysock:unix:/k;term:tmux"), cwd: "")
        #expect(plan.steps.first == .tmuxPane(pane: "%1", socket: "", hostBundleIDs: [LandingPlan.weztermBundleID]))
        let terminalSteps = plan.steps.filter { step in
            switch step {
            case .weztermPane, .kittyWindow: return true
            default: return false
            }
        }
        #expect(terminalSteps.isEmpty)
    }

    /// A session with no terminal — a service, a daemon, an app — lands on
    /// the app its chain runs in, or nowhere: never on a terminal its
    /// environment remembered from whoever started it.
    @Test func aDetachedSessionLandsOnItsHostOrOpensTheDetail() {
        let codex = LandingPlan.make(handle: LandingHandle("detached:1;app:com.openai.codex;host:codexApp"), cwd: "/Users/me/app")
        #expect(codex.steps == [.activateApp(bundleIDs: HostAppKind.codexApp.bundleIDs)], "an agent's own app opens no folder")
        #expect(codex.precision == .app)

        let vscode = LandingPlan.make(handle: LandingHandle("detached:1;app:com.microsoft.VSCode;host:vsCode"), cwd: "/Users/me/app", pid: 900)
        #expect(vscode.steps == [
            .openFolder(bundleIDs: HostAppKind.vsCode.bundleIDs, path: "/Users/me/app"),
            .activateApp(bundleIDs: HostAppKind.vsCode.bundleIDs),
            .activateOwner(pid: 900),
        ])

        let apps: [(String, HostAppKind)] = [
            ("detached:1;host:claudeApp", .claudeApp),
            ("detached:1;host:openCodeApp", .openCodeApp),
            ("detached:1;host:copilotApp", .copilotApp),
        ]
        for (raw, kind) in apps {
            #expect(LandingPlan.make(handle: LandingHandle(raw), cwd: "/Users/me/app").steps == [.activateApp(bundleIDs: kind.bundleIDs)], "\(raw)")
        }

        // A daemon: launchd on its chain and no app. Its environment's
        // terminal is whoever started it.
        let daemon = LandingHandle("detached:1;tmux:%2;iterm:w0t1p0:AB;tty:/dev/ttys004;term:iTerm.app;app:com.googlecode.iterm2")
        #expect(daemon.detached)
        #expect(LandingPlan.make(handle: daemon, cwd: "/Users/me/app", pid: 4312).isEmpty, "no Go: the detail page opens")
        #expect(LandingPlan.make(handle: LandingHandle("detached:1"), cwd: "/Users/me/app").isEmpty)

        // An app no host names: its process's owner, when it has one.
        #expect(LandingPlan.make(handle: LandingHandle("detached:1;host:other"), cwd: "", pid: 812).steps == [.activateOwner(pid: 812)])
        #expect(LandingPlan.make(handle: LandingHandle("detached:1;host:other"), cwd: "").isEmpty)

        // The process table's host, when the hook said none.
        #expect(LandingPlan.make(handle: LandingHandle("detached:1"), cwd: "", hostApp: .cursor).steps
            == [.activateApp(bundleIDs: HostAppKind.cursor.bundleIDs)])
    }

    /// An agent's own app is a host, not an editor: a terminal session
    /// whose chain passes through one still searches its tab.
    @Test func anAgentAppIsNeverAnEditor() {
        #expect(LandingPlan.editor(handle: LandingHandle(), hostApp: .codexApp) == nil)
        #expect(LandingPlan.editor(handle: LandingHandle("host:claudeApp"), hostApp: nil) == nil)
        #expect(LandingPlan.editor(handle: LandingHandle("host:vsCode"), hostApp: nil) == .vsCode)
        let tab = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys001;host:codexApp"), cwd: "/Users/me/app", hostApp: .codexApp)
        #expect(tab.steps == [.ttyTab(tty: "ttys001")])
    }

    /// Bundle ids as each app's cask quits it; paths as each app runs.
    @Test func hostsAreKnownByBundleAndByPath() {
        #expect(HostAppKind(bundleID: "com.google.antigravity") == .antigravity)
        #expect(HostAppKind(bundleID: "com.google.antigravity-ide") == .antigravity)
        #expect(HostAppKind(bundleID: "com.openai.codex") == .codexApp)
        #expect(HostAppKind(bundleID: "com.anthropic.claudefordesktop") == .claudeApp)
        #expect(HostAppKind(bundleID: "ai.opencode.desktop") == .openCodeApp)
        #expect(HostAppKind(bundleID: "com.github.githubapp") == .copilotApp)
        #expect(HostAppKind(bundleID: "com.trae.app") == .trae)
        #expect(HostAppKind(bundleID: "com.googlecode.iterm2") == nil)
        #expect(HostAppKind(bundleID: "") == nil)
        let paths: [(String, HostAppKind)] = [
            ("/Applications/Codex.app/Contents/Resources/codex app-server", .codexApp),
            ("/Applications/ChatGPT.app/Contents/Resources/codex app-server", .codexApp),
            ("/Applications/Claude.app/Contents/MacOS/Claude", .claudeApp),
            ("/Applications/OpenCode.app/Contents/MacOS/OpenCode", .openCodeApp),
            ("/Applications/GitHub Copilot.app/Contents/MacOS/GitHub Copilot", .copilotApp),
            ("/Applications/Antigravity IDE.app/Contents/MacOS/Electron", .antigravity),
            ("/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)", .vsCode),
        ]
        for (path, kind) in paths {
            #expect(HostAppKind(path: path) == kind, "\(path)")
        }
        #expect(HostAppKind(path: "/Applications/iTerm.app/Contents/MacOS/iTerm2") == nil)
        let folders = HostAppKind.allCases.filter { $0.opensFolders }
        #expect(folders == [.cursor, .vsCode, .windsurf, .zed, .trae, .antigravity, .zcode, .jetbrains, .xcode, .sublimeText, .neovide])
    }

    @Test func theLabelFollowsThePrecision() {
        var row = AgentRow(key: "claude|s1")
        #expect(!row.canFocusTerminal)
        row.landingPlan = LandingPlan.make(handle: LandingHandle("term:ghostty"), cwd: "")
        #expect(TrayRowModel.focusTitle(row, lang: .en) == "Open app")
        #expect(TrayRowModel.focusTitle(row, lang: .zh) == "打开应用")
        row.landingPlan = LandingPlan.make(handle: LandingHandle("term:vscode"), cwd: "/Users/me/app")
        #expect(TrayRowModel.focusTitle(row, lang: .en) == "Open project window")
        #expect(TrayRowModel.focusTitle(row, lang: .zh) == "打开项目窗口")
        row.landingPlan = LandingPlan.make(handle: LandingHandle("tmux:%1"), cwd: "")
        #expect(TrayRowModel.focusTitle(row, lang: .en) == "Go to terminal")
        #expect(TrayRowModel.focusTitle(row, lang: .zh) == "前往终端")
        #expect(row.landingPlan.precision == .exact)
        var app = row
        app.landingPlan = LandingPlan(steps: [.activateOwner(pid: 9)])
        #expect(TrayRowModel.focusTitle(app, lang: .en) == "Open app")
    }
}

/// Every localized key must resolve in both languages.
final class L10nTests: XCTestCase {
    func testNoKeyIsBlankInEitherLanguage() {
        for key in L10n.Key.allCases {
            XCTAssertFalse(L10n.t(key, .en).isEmpty, "empty en string for \(key)")
            XCTAssertFalse(L10n.t(key, .zh).isEmpty, "empty zh string for \(key)")
        }
    }

    func testFormatSpecifiersMatchAcrossLanguages() {
        // A %d that exists in one language but not the other crashes String(format:).
        for key in L10n.Key.allCases {
            let en = L10n.t(key, .en)
            let zh = L10n.t(key, .zh)
            XCTAssertEqual(
                en.components(separatedBy: "%d").count,
                zh.components(separatedBy: "%d").count,
                "%d count differs for \(key)"
            )
            XCTAssertEqual(
                en.components(separatedBy: "%@").count,
                zh.components(separatedBy: "%@").count,
                "%@ count differs for \(key)"
            )
        }
    }

    /// One term per concept and one punctuation — 设置 (not 偏好设置),
    /// 「」 quotes, an unspaced "——"; no developer path or "unsigned" in
    /// what a person reads.
    func testTheCopyIsConsistent() {
        for key in L10n.Key.allCases {
            let zh = L10n.t(key, .zh)
            let en = L10n.t(key, .en)
            XCTAssertFalse(zh.contains("偏好设置"), "\(key): \(zh)")
            XCTAssertFalse(zh.contains("“") || zh.contains("”"), "\(key): \(zh)")
            XCTAssertFalse(zh.contains(" ——") || zh.contains("—— "), "\(key): \(zh)")
            XCTAssertFalse(en.contains("package.sh") || zh.contains("package.sh"), "\(key)")
            XCTAssertFalse(en.localizedCaseInsensitiveContains("unsigned"), "\(key): \(en)")
        }
        XCTAssertEqual(L10n.t(.ignoreWait, .en), "Ignore")
        XCTAssertEqual(L10n.t(.ignoreWait, .zh), "忽略")
        XCTAssertEqual(L10n.t(.settings, .zh), "设置…")
    }

    /// US spelling in English ("Gray"), and no space between a Chinese
    /// word and a placeholder that may itself be Chinese ("上一步：刚刚").
    func testSpellingAndChineseSpacing() {
        for key in L10n.Key.allCases {
            XCTAssertFalse(L10n.t(key, .en).contains("Grey"), "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).contains("上一步 %@"), "\(key)")
            // A duration is Chinese too ("23分钟"): no space around it.
            XCTAssertFalse(L10n.t(key, .zh).contains("已经 %@"), "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).contains("%@ 没有"), "\(key)")
            XCTAssertFalse(L10n.t(key, .en).localizedCaseInsensitiveContains("activity feed"), "\(key)")
        }
        XCTAssertEqual(String(format: L10n.t(.explainStalled, .zh), "23分钟"), "已经23分钟没有新动静")
        XCTAssertTrue(L10n.t(.lampRuleIdle, .en).hasPrefix("Gray:"))
    }
}

/// Every user-facing string goes through the table.
final class LocalizedCopyTests: XCTestCase {
    /// One table for the tooltip, the chip and the banner.
    func testWaitKindTranslationIsSharedWithTheBuilder() {
        XCTAssertEqual(L10n.waitKind(.permission, .zh), L10n.t(.kindPermission, .zh))
        XCTAssertEqual(L10n.waitKind(.question, .zh), L10n.t(.kindInput, .zh))
        XCTAssertEqual(L10n.waitKind(.waiting, .zh), L10n.t(.kindWaiting, .zh))
    }
}

/// Durations are `DateComponentsFormatter`'s, in the interface's language:
/// one unit, rounded down, abbreviated where drawn and in full where
/// spoken; "now" below a minute — one key, so nothing redraws every tick.
/// ICU's spacing varies, so the checks read through its no-break spaces.
final class DurationTests: XCTestCase {
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    func testBelowAMinuteIsNowInEitherLanguage() {
        XCTAssertEqual(L10n.duration(2, .en), L10n.t(.now, .en))
        XCTAssertEqual(L10n.duration(59, .zh), "刚刚")
        XCTAssertEqual(L10n.duration(42, .en, spoken: true), "now")
        XCTAssertEqual(L10n.ago(1_000, nowMs: 30_000, .en), "now", "never \"now ago\"")
    }

    func testOneUnitRoundedDown() {
        XCTAssertEqual(plain(L10n.duration(600, .en)), "10m")
        XCTAssertEqual(plain(L10n.duration(659, .en)), "10m")
        XCTAssertEqual(plain(L10n.duration(7200 + 59 * 60, .en)), "2h")
        XCTAssertTrue(L10n.duration(600, .zh).contains("10"))
        XCTAssertTrue(L10n.duration(600, .zh).contains("分"), "zh tray showed English units")
        XCTAssertTrue(L10n.duration(7200, .zh).contains("小时"))
    }

    /// VoiceOver hears whole words: "4 minutes", "1 hour", never "4m".
    func testSpokenDurationsUseFullUnits() {
        XCTAssertEqual(plain(L10n.duration(60, .en, spoken: true)), "1 minute")
        XCTAssertEqual(plain(L10n.duration(240, .en, spoken: true)), "4 minutes")
        XCTAssertEqual(plain(L10n.duration(3600, .en, spoken: true)), "1 hour")
        XCTAssertEqual(plain(L10n.duration(7200, .en, spoken: true)), "2 hours")
        XCTAssertTrue(L10n.duration(240, .zh, spoken: true).contains("分钟"))
    }

    func testAgoWrapsTheDuration() {
        let now: Int64 = 1_700_000_000_000
        XCTAssertEqual(plain(L10n.ago(now - 12 * 60_000, nowMs: now, .en)), "12m ago")
        XCTAssertEqual(L10n.ago(now - 12 * 60_000, nowMs: now, .zh), String(format: L10n.t(.agoFormat, .zh), L10n.duration(12 * 60, .zh)))
    }

    /// A count picks its form — never "session(s)".
    func testNoCopyUsesAPluralHack() {
        for key in L10n.Key.allCases {
            XCTAssertFalse(L10n.t(key, .en).contains("(s)"), "\(key): a plural hack")
        }
    }
}

/// Return Truth — Glance width and Attention compact.
final class GlanceTitleTests: XCTestCase {

    @MainActor
    func testGlanceTitleBudgetFitsEightCells() {
        XCTAssertEqual(GlanceTitle.cells("Claude…"), 7)
        XCTAssertEqual(GlanceTitle.cells("Claude · 4m"), 11)
        XCTAssertEqual(GlanceTitle.cells("1 · 4m"), 6)
        XCTAssertEqual(GlanceTitle.cells("中"), 2)
        XCTAssertEqual(GlanceTitle.fit("Claude · 4m", "1 · 4m", "1"), "1 · 4m")
        XCTAssertEqual(GlanceTitle.fit("Claude…", "1"), "Claude…")
        XCTAssertEqual(GlanceTitle.fit("Antigravity", "1"), "1")
        XCTAssertLessThanOrEqual(GlanceTitle.cells("Claude…"), GlanceTitle.maxCells)
    }

    @MainActor
    func testIdleGlanceStaysEmpty() {
        let r = TrayState.assemble(
            rows: [],
            context: TrayState.Context(nowMs: 1_700_000_000_000, lang: .en)
        )
        XCTAssertEqual(r.snapshot.lamp, .idle)
        XCTAssertEqual(r.snapshot.title, "")
    }
}

/// The agent's own words are quoted as *now* only while they are fresh —
/// one rule for every surface.
final class DetailPlanTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000

    func testSelfReportFreshnessIsOneRuleForEverySurface() {
        // Codex review on #74: Details showed "Current step" past the 30
        // minutes where the story line had already withdrawn it. Every
        // surface reads this one rule.
        XCTAssertTrue(SessionFacts(lastEventMs: now - 5 * 60 * 1000).selfReportFresh(at: now))
        XCTAssertFalse(SessionFacts(lastEventMs: now - 31 * 60 * 1000).selfReportFresh(at: now), "the headline and the detail page share this gate")
    }

    func testTheLastMessageNeverImpliesWaiting() {
        let row = AgentRow(key: "claude|s1", status: .running(stalled: false))
        let said = SessionFacts(lastWords: "Waiting for your review.", lastEventMs: now)
        let detail = DetailModel.make(row: row, facts: said, lang: .en, nowMs: now)
        XCTAssertEqual(detail.lastMessage, "Waiting for your review.")
        XCTAssertFalse(row.isBlocked, "words never write Waiting")
        XCTAssertFalse(detail.canDismiss)
    }
}

/// Clarity fixes — each test pins one defect found by reading the code: the
/// value the user would have seen, before and after.
@MainActor
@Suite("Terminal tab script", .serialized)
struct TerminalTabScriptTests {
    // MARK: - 9 · the tab search activates only on a match

    @Test(arguments: [TerminalFocus.terminalTabScript(tty: "ttys003"), TerminalFocus.iTermTabScript(tty: "ttys003")])
    func aTabSearchActivatesOnlyOnAMatch(script: String) throws {
        let match = try #require(script.range(of: "if ttyName is \"/dev/ttys003\" or ttyName is \"ttys003\""))
        let activate = try #require(script.range(of: "activate"))
        #expect(activate.lowerBound > match.upperBound, "activating before the search brought an unrelated window forward")
    }

    /// `ttys1` must not land on `ttys10`'s tab.
    @Test(arguments: [TerminalFocus.terminalTabScript(tty: "ttys1"), TerminalFocus.iTermTabScript(tty: "ttys1")])
    func aTabSearchMatchesTheWholeDeviceName(script: String) {
        #expect(!script.contains("contains"))
    }

    @Test func theITermSessionSearchActivatesOnlyOnItsUniqueID() throws {
        let script = TerminalFocus.iTermSessionScript(uniqueID: "9F1C-\"x")
        let match = try #require(script.range(of: "if (unique id of s as text) is \"9F1C-\\\"x\""))
        let activate = try #require(script.range(of: "activate"))
        #expect(activate.lowerBound > match.upperBound)
    }
}

/// The defects a fresh audit turned up.
///
/// Each of these is a place where the code said something it had not
/// measured, dropped work it had been asked to do, or let a click reach
/// nothing without saying so.
final class RowActionNoticeTests: XCTestCase {

    @MainActor
    private func store(_ lang: ResolvedLanguage = .en) -> StatusStore {
        StatusStore(lang: lang)
    }

    private func liveRow() -> AgentRow {
        var row = AgentRow(key: "claude|s1", status: .running(stalled: false))
        row.task = "Fix the auth module"
        row.liveProcess = true
        return row
    }

    // MARK: D-6 / D-7 · a click that reached nothing says so

    @MainActor
    func testAnActionNoticeIsAttachedToItsOwnRow() {
        let s = store()
        let row = liveRow()
        XCTAssertNil(s.rowActionNotices[row.key])
        s.noteRowAction(row.key, RowNotice(text: s.tr(.focusFailed)))
        XCTAssertEqual(s.rowActionNotices[row.key]?.text, s.tr(.focusFailed))

        var other = liveRow()
        other.key = "codex|s2"
        XCTAssertNil(s.rowActionNotices[other.key], "a notice belongs to the row that was clicked")
    }

    @MainActor
    func testEveryFailureSentenceIsRealCopyInBothLanguages() {
        // These only ever appear when something went wrong, which is exactly
        // when an untranslated or empty string would be found by a user
        // rather than by us.
        for key in [L10n.Key.focusFailed, .focusAppOnly, .focusAppOnlyAutomation] {
            XCTAssertFalse(L10n.t(key, .en).isEmpty, "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).isEmpty, "\(key)")
            XCTAssertNotEqual(L10n.t(key, .en), L10n.t(key, .zh), "\(key)")
        }
    }
}

// MARK: - Row words

/// What a row says — the headline and the why — the lamp's one-sentence
/// rule, and the row face and detail page built on them. A row carries its
/// status; what its session said lately (`SessionFacts`) is read beside it.
@Suite("Row words")
struct RowWordsTests {
    let now: Int64 = 1_800_000_000_000
    let minute: Int64 = 60_000

    private func session(_ agent: AgentID = .claude, task: String = "Refactor the settings panes") -> AgentRow {
        var row = AgentRow(key: SessionKey(agent, "s1"), status: .running(stalled: false))
        row.session = "s1"
        row.task = task
        row.cwd = "/Users/me/pulse"
        row.liveProcess = true
        return row
    }

    /// What the session said a minute ago.
    private var said: SessionFacts { SessionFacts(lastEventMs: now - minute) }

    private func blocked(kind: AttentionKind = .permission, inFront: Bool = false) -> AgentRow {
        var row = session()
        row.status = .needsYou(Block(kind: kind, ask: "Bash: npm test", sinceMs: now - 4 * minute, inFront: inFront))
        return row
    }

    private func stalled() -> AgentRow {
        var row = session()
        row.status = .running(stalled: true)
        return row
    }

    private func why(_ row: AgentRow, _ lang: ResolvedLanguage = .en, facts: SessionFacts? = nil) -> String {
        TrayRowModel.why(row, facts: facts ?? said, lang: lang, nowMs: now)
    }

    private func face(_ row: AgentRow, _ facts: SessionFacts? = nil, lang: ResolvedLanguage = .en) -> TrayRowModel {
        TrayRowModel.make(TrayRowModel.Input(row: row, facts: facts ?? said, lang: lang, nowMs: now))
    }

    private func headline(_ row: AgentRow, facts: SessionFacts? = nil) -> String {
        TrayRowModel.headline(row, facts: facts ?? said, lang: .en, nowMs: now)
    }

    // MARK: - Why: which evidence, and since when

    /// One golden why per state, in both languages: what put the row
    /// there, and since when — in plain words (never "hook", never "now
    /// ago"). The rest of this suite checks structure.
    @Test func eachStateHasOneWhy() {
        func ago(_ minutes: Int64, _ lang: ResolvedLanguage) -> String { L10n.ago(now - minutes * minute, nowMs: now, lang) }
        func quiet(_ minutes: Int64) -> String { L10n.duration(Double(minutes * 60), .zh) }
        var turn = session(.codex)
        turn.status = .yourTurn(sinceMs: now - 2 * minute)
        var justNow = session(.codex)
        justNow.status = .yourTurn(sinceMs: now - 2_000)
        var atPrompt = session(.pi)
        atPrompt.status = .recent(.atPrompt)
        var ended = session()
        ended.liveProcess = false
        ended.status = .recent(.ended(atMs: now - 5 * minute))
        var gone = session()
        gone.status = .recent(.quiet)
        var silent = session()
        silent.status = .recent(.silent)
        let process = AgentRow(key: .process(.cursor, pid: 7), status: .processOnly)
        let failed = SessionFacts(lastError: "rate limit reached", lastEventMs: now - 2 * minute, failedTurn: true)
        let stopped = SessionFacts(lastEventMs: now - minute, stopped: true)
        let silence = SessionFacts(lastEventMs: now - 23 * minute)
        let lastStep = SessionFacts(lastStep: SessionBook.Step(tool: "Bash", target: "swift test", ms: now - 23 * minute), lastEventMs: now - 23 * minute)
        let cases: [(AgentRow, SessionFacts, String, String)] = [
            (blocked(), said, "Asked permission · 4m ago", "请求权限 · \(ago(4, .zh))"),
            (blocked(kind: .question), said, "Asked a question · 4m ago", "在问你 · \(ago(4, .zh))"),
            (
                blocked(inFront: true), said, "Asked permission · 4m ago — it was in front of you, so no banner yet",
                "请求权限 · \(ago(4, .zh))——当时它就在你眼前，所以先不发通知"
            ),
            (turn, said, "Turn ended · 2m ago", "回合结束 · \(ago(2, .zh))"),
            (justNow, said, "Turn ended · now", "回合结束 · 刚刚"),
            (turn, failed, "Turn failed · 2m ago", "回合出错 · \(ago(2, .zh))"),
            (session(), said, "Working · 1m ago", "在工作 · \(ago(1, .zh))"),
            (session(), SessionFacts(), "Working — no step reported yet", "在工作——还没有报告任何一步"),
            (stalled(), silence, "Nothing new for 23m", "已经\(quiet(23))没有新动静"),
            (stalled(), lastStep, "Nothing new for 23m — last step: Bash · swift test", "已经\(quiet(23))没有新动静——上一步：Bash · swift test"),
            (stalled(), SessionFacts(), "Running, but its last step has no time", "在运行，但不知道它上一步的时间"),
            (atPrompt, said, "At its prompt · 1m ago", "停在提示符 · \(ago(1, .zh))"),
            (atPrompt, stopped, "Stopped by you · 1m ago", "你中止了 · \(ago(1, .zh))"),
            (ended, said, "Session ended · 5m ago", "会话已结束 · \(ago(5, .zh))"),
            (gone, said, "Nothing heard for 1m and no process to watch — moved to recent", "已经\(quiet(1))没有消息，也看不到进程——移到最近"),
            (silent, said, "Nothing heard for 1m — moved to recent", "已经\(quiet(1))没有消息——移到最近"),
            (process, SessionFacts(), "Started before Pulse — details after its next step", "在 Pulse 之前启动——下一步之后显示详情"),
        ]
        for (row, facts, en, zh) in cases {
            #expect(why(row, .en, facts: facts) == en)
            #expect(why(row, .zh, facts: facts) == zh)
        }
        #expect(TrayRowModel.why(process, lang: .en, nowMs: now, connected: false) == "Seen as a process only — Pulse isn't connected to it yet")
        #expect(TrayRowModel.why(process, lang: .zh, nowMs: now, connected: false) == "只看到进程——Pulse 还没有连接它")
        for lang in [ResolvedLanguage.en, .zh] {
            for key in L10n.Key.allCases where "\(key)".hasPrefix("explain") {
                let text = L10n.t(key, lang).lowercased()
                #expect(!text.contains("hook"), "\(key): \(text)")
            }
        }
    }

    // MARK: - Why: plain words, no vendor event

    /// The why says what happened and when, in the words the banner and the
    /// timeline use — never the vendor's event name (that is the timeline's
    /// monospaced column, and Settings → Hooks), nor a column that is not a
    /// name.
    @Test func theWhyNamesNoVendorEvent() {
        for event in ["PermissionRequest", "/Users/me/secret", "hook event with spaces"] {
            var facts = said
            facts.stateEvent = event
            #expect(why(blocked(), facts: facts) == why(blocked()))
            let face = TrayRowModel.make(TrayRowModel.Input(row: blocked(), facts: facts, lang: .en, nowMs: now))
            #expect(!face.accessibilityLabel.contains(event), "VoiceOver hears no event name either")
        }
    }

    /// One phrase per wait, everywhere: the why, the row's second line when
    /// the agent said nothing, the timeline and the banner say the same.
    @Test func aWaitHasOnePhraseEverywhere() {
        let cases: [(AttentionKind, String, String)] = [
            (.permission, "Asked permission", "请求权限"),
            (.question, "Asked a question", "在问你"),
            (.waiting, "Waiting for input", "等待输入"),
        ]
        for (kind, en, zh) in cases {
            #expect(L10n.waitKind(kind, .en) == en)
            #expect(L10n.waitKind(kind, .zh) == zh)
            var row = session()
            row.status = .needsYou(Block(kind: kind, sinceMs: now - 4 * minute))
            #expect(why(row).hasPrefix(en))
            #expect(face(row).secondLine?.text == en)
            #expect(SessionBook.Effect.raised(kind).text(.en) == en)
            #expect(WaitingBanner.body(row, lang: .zh) == zh)
        }
        for lang in [ResolvedLanguage.en, .zh] {
            for key in L10n.Key.allCases {
                let text = L10n.t(key, lang)
                #expect(!text.hasPrefix("Raised"), "\(key)")
                #expect(!text.contains("变红"), "\(key)")
                #expect(text != "Permission" && text != "需要授权", "\(key)")
            }
        }
    }

    /// A failed turn says so, quietly, with its error's first line; the
    /// lamp stays grey.
    @Test func aFailedTurnIsVisible() {
        var row = session(.codex)
        row.status = .yourTurn(sinceMs: now - 2 * minute)
        let failed = SessionFacts(lastError: "rate limit reached", lastEventMs: now - 2 * minute, failedTurn: true)
        let model = face(row, failed)
        #expect(model.secondLine == TrayRowModel.SecondLine(kind: .failure, text: "Turn failed: rate limit reached"))
        #expect(face(row, failed, lang: .zh).secondLine?.text == "回合出错：rate limit reached")
        #expect(model.lamp == .done)
        #expect(model.lamp.isGrey)
        let silent = SessionFacts(lastEventMs: now - 2 * minute, failedTurn: true)
        #expect(face(row, silent).secondLine == nil, "no words, no second line — the why says it")
    }

    /// A failed step says "failed" on the row's step line; a subagent's step
    /// says whose it is.
    @Test func aFailedOrSubagentStepIsMarked() {
        let step = SessionBook.Step(tool: "Bash", target: "swift test", ms: now - minute, failed: true, tookMs: 0, sub: "a1")
        let facts = SessionFacts(lastStep: step, lastEventMs: now - minute)
        #expect(face(session(), facts).secondLine == TrayRowModel.SecondLine(kind: .step, text: "Subagent · Bash · swift test · failed · 1m ago"))
        let zh = face(session(), facts, lang: .zh).secondLine?.text
        #expect(zh == "子代理 · Bash · swift test · 失败 · " + L10n.ago(now - minute, nowMs: now, .zh))
    }

    /// The live tool — the one the agent said started and has not finished
    /// — is "Now: …" with how long it has gone on; never a finished step.
    @Test func aLiveToolIsNowNotAStep() {
        let live = SessionBook.Step(tool: "Bash", target: "npm test", ms: now - 3 * minute)
        let done = SessionBook.Step(tool: "Read", target: "a.swift", ms: now - 4 * minute)
        let facts = SessionFacts(lastStep: done, runningSteps: [live], lastEventMs: now - 3 * minute)
        #expect(face(session(), facts).secondLine == TrayRowModel.SecondLine(kind: .now, text: "Now: Bash · npm test · 3m"))
        #expect(face(session(), facts, lang: .zh).secondLine?.text == "当前：Bash · npm test · " + L10n.duration(3 * 60, .zh))
        let young = SessionFacts(runningSteps: [SessionBook.Step(tool: "Bash", target: "npm test", ms: now - 20_000)], lastEventMs: now - 20_000)
        #expect(face(session(), young).secondLine?.text == "Now: Bash · npm test")
        let finished = SessionFacts(lastStep: done, lastEventMs: now - 4 * minute)
        #expect(face(session(), finished).secondLine?.kind == .step, "a finished step is never live")
    }

    /// The detail page says the same why as the row for a process Pulse is
    /// not connected to.
    @Test func aProcessOnlyRowSaysWhetherItIsConnected() {
        let row = AgentRow(key: .process(.cursor, pid: 7), status: .processOnly)
        let detail = DetailModel.make(row: row, lang: .en, nowMs: now, connected: false)
        #expect(detail.why == TrayRowModel.why(row, lang: .en, nowMs: now, connected: false))
        #expect(detail.why != TrayRowModel.why(row, lang: .en, nowMs: now, connected: true))
    }

    /// The book carries the event into the why: a raise and its echo keep
    /// the first event; a held turn lands with its own.
    @Test func theBookCarriesTheEventIntoTheWhy() {
        var book = SessionBook()
        let key = SessionKey(.claude, "s1")
        book.apply(AttentionRecord(agent: .claude, kind: .permission, ms: now - 4 * minute, message: "Bash: npm test", session: "s1", tool: "Bash", event: "PermissionRequest"), nowMs: now)
        book.apply(AttentionRecord(agent: .claude, kind: .permission, ms: now - 4 * minute + 6_000, message: "Claude needs your permission to use Bash", session: "s1", event: "Notification"), nowMs: now)
        #expect(book.facts(for: key).stateEvent == "PermissionRequest", "the echo keeps the first raise's event")
        book.apply(AttentionRecord(agent: .claude, kind: .turn, ms: now - 4 * minute + 9_000, session: "s1", event: "Stop"), nowMs: now)
        #expect(book.facts(for: key).stateEvent == "PermissionRequest", "held inside the grace")
        book.settleHeldTurns(nowMs: now)
        let facts = book.facts(for: key)
        #expect(facts.stateEvent == "Stop", "the held turn lands with its own event")
        #expect(facts.lastEvent == "Stop")
    }

    /// A stalled row's second line is its why, which names its last step.
    @Test func aStalledRowNamesItsLastStep() {
        let row = stalled()
        let facts = SessionFacts(
            lastStep: SessionBook.Step(tool: "Bash", target: "swift test", ms: now - 23 * minute),
            lastEventMs: now - 23 * minute
        )
        #expect(face(row, facts).secondLine == TrayRowModel.SecondLine(kind: .warning, text: why(row, facts: facts)))
    }

    /// A running row's quiet second line is its last step, worded as a
    /// past step; its time slot is this turn's duration.
    @Test func aRunningRowShowsItsLastStepAndItsTurn() {
        let row = session()
        var facts = SessionFacts(
            lastStep: SessionBook.Step(tool: "Bash", target: "swift test", ms: now - 12 * minute),
            turnStartMs: now - 14 * minute,
            lastEventMs: now - minute
        )
        let en = face(row, facts)
        #expect(en.secondLine == TrayRowModel.SecondLine(kind: .step, text: "Bash · swift test · 12m ago"))
        #expect(en.age == "14m")
        #expect(en.accessibilityLabel.contains("Bash · swift test"))
        let zh = face(row, facts, lang: .zh)
        #expect(zh.secondLine?.text == "Bash · swift test · " + L10n.ago(now - 12 * minute, nowMs: now, .zh))
        #expect(zh.age == L10n.duration(14 * 60, .zh))
        // Under a minute the turn and the step both say "now".
        facts.turnStartMs = now - 20_000
        facts.lastStep = SessionBook.Step(tool: "Read", target: "", ms: now - 10_000)
        let young = face(row, facts)
        #expect(young.age == "now")
        #expect(young.secondLine?.text == "Read · now")
    }

    /// No step, no second line: a Cursor or OpenCode row stays one line,
    /// and a row whose turn start is unknown shows when it last moved.
    @Test func aRowWithoutStepsStaysOneLine() {
        let model = face(session(.cursor))
        #expect(model.secondLine == nil)
        #expect(model.age == String(format: L10n.t(.agoFormat, .en), "1m"))
    }

    /// Step words say what was reported, never that it is still going.
    @Test func noStepWordingSaysRunning() {
        let row = stalled()
        let step = SessionBook.Step(tool: "Edit", target: "a.swift", ms: now - 30 * minute)
        let facts = SessionFacts(lastStep: step, turnStartMs: now - 40 * minute, lastEventMs: now - 30 * minute)
        for lang in [ResolvedLanguage.en, .zh] {
            var texts = [why(row, lang, facts: facts), TrayRowModel.stepLine(step, nowMs: now, lang: lang)]
            texts += [L10n.t(.stepStalled, lang), L10n.t(.timelineHeading, lang), L10n.t(.stepThisTurn, lang)]
            let timeline = SurfaceFixtures.detailTimeline(lang: lang).timeline
            texts += timeline.flatMap { [$0.time, $0.effect] }
            for text in texts {
                #expect(!text.lowercased().contains("running"), "\(text)")
                #expect(!text.contains("正在"), "\(text)")
            }
        }
    }

    /// The detail page's timeline: what was heard, newest first — the
    /// event, what it did (steps among it) — rebuilt by the replay, and this
    /// turn's duration as a fact.
    @Test func theDetailShowsTheTimelineAndThisTurn() {
        let detail = SurfaceFixtures.detailTimeline(lang: .en)
        let lines = detail.timeline.map { "\($0.event) \($0.effect)" }
        #expect(lines == [
            "PostToolUse Bash · swift test · 2.3s",
            "PreCompact Not used — not an installed event",
            "PostToolUse Edit · Bash · 1 failed",
            "PostToolUse Answered",
            "Notification Same ask again",
            "PermissionRequest Asked permission",
            "PostToolUse Read · Edit ×3",
            "UserPromptSubmit Prompt",
        ])
        #expect(detail.timeline.first?.time == "2m ago")
        let alerts = detail.timeline.filter { $0.tone == .alert }.count
        #expect(alerts == 1, "only the raise is red")
        let failures = detail.timeline.filter { $0.tone == .failure }.count
        #expect(failures == 1, "the run with a failed step")
        let turn = detail.turn.first { $0.label == L10n.t(.stepThisTurn, .en) }
        #expect(turn?.value == "14m · 8 steps (1 failed)")
        let zh = SurfaceFixtures.detailTimeline(lang: .zh)
        let zhTurn = zh.turn.first { $0.label == "本轮" }
        #expect(zhTurn?.value == L10n.duration(14 * 60, .zh) + " · 8 步（1 步失败）")
        let zhEffects = zh.timeline.map { $0.effect }
        #expect(zhEffects.contains(L10n.waitKind(.permission, .zh)))
        #expect(zhEffects.contains("未采用——不是已安装的事件"))
        let zhEvents = zh.timeline.map { $0.event }
        let enEvents = detail.timeline.map { $0.event }
        #expect(zhEvents == enEvents, "event names are the vendor's, in any language")
    }

    /// Orange is only a stall — a turn's error is a fact in the detail page,
    /// not a lamp.
    @Test func anErrorIsNotAnOrangeLamp() {
        let model = face(session(), SessionFacts(lastError: "npm ERR! missing script: test", lastEventMs: now - minute))
        #expect(model.lamp == .running)
    }

    @Test func theSameRowAndInstantAlwaysSayTheSameThing() {
        let input = TrayRowModel.Input(row: blocked(), facts: said, lang: .en, nowMs: now)
        let first = TrayRowModel.make(input)
        let second = TrayRowModel.make(input)
        #expect(first == second)
    }

    @Test func thePinnedClockIsTheOneTheSentenceMeasuresFrom() {
        let row = blocked()
        let early = TrayRowModel.why(row, facts: said, lang: .en, nowMs: now)
        let later = TrayRowModel.why(row, facts: said, lang: .en, nowMs: now + 60 * minute)
        #expect(early != later)
    }

    // MARK: - Headline: the tray hero

    @Test func theTaskLeadsEvenWhenWordsAreFresh() {
        let facts = SessionFacts(lastWords: "All tests pass.", lastEventMs: now - minute)
        #expect(headline(session(), facts: facts) == "Refactor the settings panes")
    }

    @Test func freshWordsLeadOnlyWithoutATask() {
        let row = session(task: "")
        #expect(headline(row, facts: SessionFacts(lastWords: "All tests pass.", lastEventMs: now - minute)) == "All tests pass.")
        #expect(headline(row, facts: SessionFacts(lastWords: "All tests pass.", lastEventMs: now - 45 * minute)) == "pulse", "stale words fall back to the project")
    }

    @Test func aSessionWithNothingToSayNamesItsHandle() {
        var row = session(task: "")
        row.cwd = ""
        #expect(headline(row) == "Session · no title yet")
        row.landingPlan = LandingPlan(steps: [.ttyTab(tty: "ttys003")])
        #expect(headline(row) == L10n.t(.sessionNoTitle, .en))
        #expect(TrayRowModel.headline(row, lang: .zh, nowMs: now) == "会话 · 暂无标题")
    }

    @Test func aWaitLeadsWithWhatThePersonMustRecognise() {
        var row = blocked()
        let words = SessionFacts(lastWords: "Fresh words never displace the question.", lastEventMs: now - minute)
        #expect(headline(row, facts: words) == "Refactor the settings panes")
        row.task = ""
        #expect(headline(row, facts: words) == "pulse")
        row.cwd = ""
        #expect(headline(row, facts: words) == L10n.t(.needsYou, .en))
    }

    @Test func aProcessOnlyRowSaysWhatLittleIsTrue() {
        var row = AgentRow(key: .process(.codex, pid: 9), status: .processOnly)
        row.task = "never shown"
        #expect(headline(row) == L10n.t(.appDetectedNoDetails, .en))
        row.landingPlan = LandingPlan(steps: [.ttyTab(tty: "ttys003")])
        #expect(headline(row) == "Terminal session · no events yet")
        #expect(TrayRowModel.headline(row, lang: .zh, nowMs: now) == "终端会话 · 尚未收到事件")
        for lang in [ResolvedLanguage.en, .zh] {
            for key in [L10n.Key.terminalDetectedNoDetails, .appDetectedNoDetails, .sessionNoTitle] {
                let text = L10n.t(key, lang)
                #expect(!text.lowercased().contains("running") && !text.contains("运行"), "never running for a row that is not: \(text)")
            }
        }
    }

    @Test func aBlockedRowCarriesItsAsk() {
        let row = blocked()
        #expect(TrayRowModel.ask(row) == "Bash: npm test")
        #expect(TrayRowModel.stateText(row, lang: .en) == L10n.t(.needsYou, .en), "one word per concept")
    }

    // MARK: - The lamp explanation

    @Test func aRedLampSaysOneLine() {
        var other = session(.codex)
        other.key = "codex|b"
        let rule = TrayState.lampRule(counts: TrayState.Counts(rows: [blocked(), other]))
        #expect(rule == .blocked)
        let sentence = TrayState.lampSentence(rule, lang: .en)
        #expect(sentence == L10n.t(.lampRuleBlocked, .en))
        #expect(!sentence.contains("\n"))
    }

    /// The tooltip is the lamp's rule (`lampSentence`), red included: it
    /// names no session — the tray does. VoiceOver says the same for a
    /// coloured lamp.
    @Test func theTooltipIsTheLampsRule() {
        var old = blocked()
        old.status = .needsYou(Block(kind: .permission, ask: "Bash: ls", sinceMs: now - 8 * minute))
        var young = session(.copilot)
        young.key = "copilot|b"
        young.cwd = "/Users/me/other"
        young.status = .needsYou(Block(kind: .question, sinceMs: now - 2 * minute))
        var running = session(.codex)
        running.key = "codex|c"
        let rows = [young, old, running]
        for lang in [ResolvedLanguage.en, .zh] {
            let snapshot = TrayState.assemble(rows: rows, context: .init(nowMs: now, lang: lang)).snapshot
            #expect(snapshot.tooltip == TrayState.lampSentence(.blocked, lang: lang))
            #expect(snapshot.accessibilityLabel == snapshot.tooltip)
            #expect(!snapshot.tooltip.contains("Claude") && !snapshot.tooltip.contains("pulse"), "no agent, no project")
        }
        let green = TrayState.assemble(rows: [running], context: .init(nowMs: now, lang: .en)).snapshot
        #expect(green.tooltip == L10n.t(.lampRuleRunning, .en))
    }

    /// VoiceOver says a grey lamp's state in a word — your turn, process
    /// only, idle — never "Idle" for every grey.
    @Test func aGreyLampSaysItsStateToVoiceOver() {
        var turn = session(.codex)
        turn.status = .yourTurn(sinceMs: now - minute)
        let process = AgentRow(key: .process(.codex, pid: 4), status: .processOnly)
        func label(_ rows: [AgentRow], _ lang: ResolvedLanguage = .en) -> String {
            TrayState.assemble(rows: rows, context: .init(nowMs: now, lang: lang)).snapshot.accessibilityLabel
        }
        #expect(label([turn]) == "Done")
        #expect(label([turn], .zh) == "好了")
        #expect(label([process]) == "Detected")
        #expect(label([]) == "Idle")
        #expect(label([stalled()]) == L10n.t(.lampRuleStalled, .en))
    }

    @Test func aProcessOnlySessionIsAGreyRuleNotAnOrangeOne() {
        var process = AgentRow(key: .process(.cursor, pid: 3), status: .processOnly)
        process.liveProcess = true
        let rule = TrayState.lampRule(counts: TrayState.Counts(rows: [process]))
        #expect(rule == .processOnly)
        #expect(TrayState.lampSentence(rule, lang: .zh) == L10n.t(.lampRuleProcessOnly, .zh))
    }

    @Test func aStalledLampNamesNoThreshold() {
        let rule = TrayState.lampRule(counts: TrayState.Counts(rows: [stalled()]))
        #expect(rule == .stalled)
        let sentence = TrayState.lampSentence(rule, lang: .en)
        #expect(!sentence.contains("20"))
    }

    @Test func aGreyLampWithATurnSaysWhoseTurn() {
        var turn = session(.codex)
        turn.status = .yourTurn(sinceMs: now - minute)
        let process = AgentRow(key: .process(.codex, pid: 4), status: .processOnly)
        let rule = TrayState.lampRule(counts: TrayState.Counts(rows: [process, turn]))
        #expect(rule == .yourTurn, "a finished turn outranks a bare process")
    }

    // MARK: - The lamp's shape and tone, per state

    @Test func everyStateHasItsShapeAndTone() {
        typealias Status = AgentRow.Status
        #expect(Lamp(Status.needsYou(Block(kind: .permission))) == .waiting)
        #expect(Lamp(Status.running(stalled: false)) == .running)
        #expect(Lamp(Status.running(stalled: true)) == .stalled)
        #expect(Lamp(Status.yourTurn(sinceMs: now)) == .done)
        #expect(Lamp(Status.recent(.atPrompt)) == .idle)
        #expect(Lamp(Status.processOnly) == .processOnly, "a process is never orange")
    }

    /// The menu bar draws the lamp of the rule that set it: the same six
    /// lamps as the rows.
    @Test func theMenuBarLampUsesTheSameShapes() {
        #expect(Lamp(TrayState.LampRule.blocked) == .waiting)
        #expect(Lamp(TrayState.LampRule.running) == .running)
        #expect(Lamp(TrayState.LampRule.stalled) == .stalled)
        #expect(Lamp(TrayState.LampRule.yourTurn) == .done)
        #expect(Lamp(TrayState.LampRule.recent) == .idle)
        #expect(Lamp(TrayState.LampRule.idle) == .idle)
        #expect(Lamp(TrayState.LampRule.processOnly) == .processOnly)
    }

    // MARK: - The row face

    @Test func aPermissionRowShowsItsAskOnce() {
        let model = SurfaceFixtures.rowModel(SurfaceFixtures.rowPermission(), lang: .en)
        #expect(model.lamp == .waiting)
        #expect(model.secondLine == TrayRowModel.SecondLine(kind: .ask, text: "Bash: npm run build"))
        let menu = model.menu.map { $0.action }
        #expect(menu == [.focus, .details, .watchTurn, .dismiss], "every verb is in the menu once")
        let ignore = model.menu.first { $0.action == .dismiss }?.title
        #expect(ignore == "Ignore", "one word for setting a wait aside: the tray, the detail and the banner")
        // The only time on a waiting row is how long it has waited.
        let waited = TrayRowModel.rowTime(SurfaceFixtures.rowPermission().row, nowMs: SurfaceFixtures.nowMs, lang: .en)
        #expect(model.age == waited)
    }

    /// The context menu teaches the keys: each item carries the tray key
    /// that does the same — the tray has no key legend of its own.
    @Test func theContextMenuShowsEachItemsKey() {
        let model = SurfaceFixtures.rowModel(SurfaceFixtures.rowPermission(), lang: .en)
        let keys: [TrayKeys.Key?] = model.menu.map { $0.key }
        let expected: [TrayKeys.Key?] = [.enter, .right, .watchTurn, .dismiss]
        #expect(keys == expected)
    }

    @Test func yourTurnIsQuietAndSaysSo() {
        let model = SurfaceFixtures.rowModel(SurfaceFixtures.rowTurn(), lang: .zh)
        #expect(model.lamp == .done)
        #expect(model.lamp.isGrey)
        #expect(model.turnLabel == "好了")
        #expect(model.secondLine == nil)
        #expect(model.accessibilityLabel.contains("好了"))
    }

    @Test func aProcessOnlyRowIsQuietGrey() {
        let model = SurfaceFixtures.rowModel(SurfaceFixtures.rowProcessOnly(), lang: .en)
        #expect(model.lamp == .processOnly)
        #expect(model.secondLine == nil, "grey is not a warning")
        let actions = model.menu.map { $0.action }
        #expect(actions == [.details, .hide], "details and hide only; nothing to ignore, nowhere to go")
        #expect(!model.canFocus)
    }

    @Test func theProjectIsNotRepeatedWhenItIsTheHeadline() {
        var sample = SurfaceFixtures.rowPermission()
        sample.row.task = ""
        let model = SurfaceFixtures.rowModel(sample, lang: .en)
        #expect(model.headline == "app")
        #expect(model.project == "")
    }

    @Test func aWaitWithoutWordsNamesItsKind() {
        var sample = SurfaceFixtures.rowPermission()
        sample.row.status = .needsYou(Block(kind: .permission, sinceMs: SurfaceFixtures.nowMs - 2 * 60_000))
        let model = SurfaceFixtures.rowModel(sample, lang: .en)
        #expect(model.secondLine == TrayRowModel.SecondLine(kind: .ask, text: L10n.waitKind(.permission, .en)))
    }

    @Test func everyFixtureSpeaksBothLanguages() {
        for lang in [ResolvedLanguage.en, .zh] {
            for fixture in SurfaceFixtures.all(lang: lang) {
                if case .row(let model, _) = fixture.value {
                    #expect(!model.headline.isEmpty, "\(fixture.name)")
                    #expect(!model.why.isEmpty, "\(fixture.name)")
                    #expect(model.lang == lang)
                }
            }
        }
    }

    /// The observability fixtures say what they are named for: the live
    /// tool, a failed step, a failed turn, a stop, a process Pulse is not
    /// connected to.
    @Test func theObservabilityFixturesSayWhatTheyShow() {
        let live = SurfaceFixtures.rowModel(SurfaceFixtures.rowLiveTool(), lang: .en)
        #expect(live.secondLine?.kind == .now)
        #expect(live.secondLine?.text == "Now: bash · npm test · 3m")
        let failedStep = SurfaceFixtures.rowModel(SurfaceFixtures.rowFailedStep(), lang: .en)
        #expect(failedStep.secondLine?.text == "Subagent · Bash · swift test · failed · 1m ago")
        let failedTurn = SurfaceFixtures.rowModel(SurfaceFixtures.rowFailedTurn(), lang: .en)
        #expect(failedTurn.why == "Turn failed · 2m ago")
        #expect(failedTurn.secondLine?.kind == .failure)
        let stopped = SurfaceFixtures.rowModel(SurfaceFixtures.rowStopped(), lang: .zh)
        #expect(stopped.why.hasPrefix("你中止了"))
        let unconnected = SurfaceFixtures.rowModel(SurfaceFixtures.rowProcessOnly(), lang: .en, connected: false)
        #expect(unconnected.why == L10n.t(.explainProcessOnlyUnconnected, .en))
        let failedDetail = SurfaceFixtures.detail(SurfaceFixtures.rowFailedTurn(), lang: .en)
        #expect(failedDetail.caveat == "This agent doesn't report waits", "Codex cannot")
        #expect(failedDetail.error != nil)
        #expect(SurfaceFixtures.detailPermission(lang: .en).caveat == nil, "Claude can: nothing to say")
        let subagent = SurfaceFixtures.detailSubagent(lang: .en).timeline.map { $0.effect }
        #expect(subagent == [
            "Read · Edit",
            "Subagent · Started or finished",
            "Subagent · Grep · Read ×2",
            "Subagent · Started or finished",
            "Prompt",
        ])
    }

    // MARK: - The detail page

    @Test func theDetailPageSaysTheSameWhyAsTheRow() {
        let sample = SurfaceFixtures.rowPermission()
        let face = SurfaceFixtures.rowModel(sample, lang: .en)
        let detail = SurfaceFixtures.detail(sample, lang: .en)
        #expect(detail.why == face.why)
        #expect(detail.lamp == face.lamp)
        #expect(detail.ask == "Bash: npm run build")
        #expect(detail.canDismiss)
        let labels = detail.facts.map { $0.label }
        #expect(!labels.contains("Source"), "how Pulse reads a session is in the report, not the page")
        #expect(!labels.contains("Model"), "the model is never shown")
    }

    @Test func theTurnDetailQuotesTheLastMessage() {
        let fixture = SurfaceFixtures.detailTurn(lang: .en)
        #expect(fixture.lastMessage != nil)
        #expect(!fixture.canDismiss)
    }

    @Test func staleWordsAreNotQuotedAsNow() {
        let detail = DetailModel.make(row: session(), facts: SessionFacts(lastWords: "old", lastEventMs: now - 45 * minute), lang: .en, nowMs: now)
        #expect(detail.lastMessage == nil)
    }

    /// The page says each thing once: the headline is its title (no second
    /// headline block), "This turn" is its one clock (no state-and-age, no
    /// start time), and a stalled row's why — already the row's second
    /// line — is not repeated.
    @Test func theDetailSaysEachThingOnce() {
        let steps = SurfaceFixtures.detailTimeline(lang: .en)
        let labels = steps.facts.map { $0.label }
        #expect(labels == [L10n.t(.detailFolder, .en)], "the folder")
        let turnLabels = steps.turn.map { $0.label }
        #expect(turnLabels == [L10n.t(.stepThisTurn, .en), L10n.t(.detailTools, .en)], "one clock, no prompt that is the title")
        let running = SurfaceFixtures.rowTimeline()
        let headline = TrayRowModel.headline(running.row, facts: running.facts, lang: .en, nowMs: SurfaceFixtures.nowMs)
        #expect(steps.headline == headline)
        #expect(steps.why != nil, "a running row's why is not its second line (the step)")

        let stalledFace = SurfaceFixtures.rowModel(SurfaceFixtures.rowStalledStep(), lang: .en)
        let stalled = SurfaceFixtures.detailStalled(lang: .en)
        #expect(stalledFace.secondLine?.kind == .warning)
        #expect(stalledFace.secondLine?.text == stalledFace.why)
        #expect(stalled.why == nil, "the stall's why is the row's second line — said once")

        let blocked = SurfaceFixtures.detailPermission(lang: .en)
        #expect(blocked.why != nil, "a wait's why is not its ask")
        #expect(blocked.ask == "Bash: npm run build")
    }

    /// The detail page carries the row's landing notice — the same words.
    @Test func theDetailCarriesTheLandingNotice() {
        let detail = SurfaceFixtures.detailAppOnly(lang: .en)
        #expect(detail.notice?.text == L10n.t(.focusAppOnlyAutomation, .en))
        let row = SurfaceFixtures.rowModel(SurfaceFixtures.rowTerminalTab(), lang: .en, appOnly: true)
        #expect(row.notice == detail.notice)
    }

    /// No placeholder rows: a fact Pulse does not have is not listed, and
    /// raw values are words.
    @Test func theDetailListsOnlyWhatItKnows() {
        var row = session()
        row.cwd = ""
        let detail = DetailModel.make(row: row, facts: said, lang: .en, nowMs: now)
        #expect(detail.facts.isEmpty, "\(detail.facts)")
    }
}

/// The defects a fresh audit turned up.
///
/// Each of these is a place where the code said something it had not
/// measured, dropped work it had been asked to do, or let a click reach
/// nothing without saying so.
final class RowErrorTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000

    private func liveRow() -> AgentRow {
        var row = AgentRow(key: "claude|s1", status: .running(stalled: false))
        row.task = "Fix the auth module"
        row.liveProcess = true
        return row
    }

    // MARK: D-2 · a fault is not crowded out

    /// A turn's last error is shown on the detail page, where
    /// it can be read in full — not guessed into a count.
    func testALastErrorIsTheDetailPagesError() {
        let failed = SessionFacts(lastError: "npm ERR! missing script: test", lastEventMs: now)
        XCTAssertEqual(DetailModel.make(row: liveRow(), facts: failed, lang: .en, nowMs: now).error, "npm ERR! missing script: test")
        XCTAssertNil(DetailModel.make(row: liveRow(), facts: SessionFacts(lastEventMs: now), lang: .en, nowMs: now).error)
    }

    func testNoErrorsIsNoFault() {
        let why = TrayRowModel.why(liveRow(), facts: SessionFacts(lastEventMs: now), lang: .en, nowMs: now)
        XCTAssertFalse(why.contains("error"), why)
    }
}

/// VoiceOver speaks up only for a new wait — who and what it asks — and
/// says nothing when the count falls or holds.
@Suite("Wait announcement")
struct WaitAnnouncementTests {
    let now: Int64 = 1_800_000_000_000

    private func waiting(_ key: SessionKey, ask: String, since: Int64) -> AgentRow {
        AgentRow(key: key, status: .needsYou(Block(kind: .permission, ask: ask, sinceMs: since)))
    }

    @Test func onlyARisingBlockedCountIsAnnounced() {
        let old = waiting("claude|a", ask: "Bash: npm test", since: now - 600_000)
        let new = waiting("copilot|b", ask: "Edit: src/main.swift", since: now - 5_000)
        let rose = WaitAnnouncement.text(previousBlocked: 1, rows: [old, new], lang: .en)
        #expect(rose == "Copilot needs you: Edit: src/main.swift", "the newest wait, in its own words")
        let held = WaitAnnouncement.text(previousBlocked: 2, rows: [old, new], lang: .en)
        #expect(held == nil)
        let fell = WaitAnnouncement.text(previousBlocked: 2, rows: [old], lang: .en)
        #expect(fell == nil, "an answered wait is not announced")
        let running = AgentRow(key: "codex|c", status: .running(stalled: false))
        let other = WaitAnnouncement.text(previousBlocked: 0, rows: [running], lang: .en)
        #expect(other == nil, "a running session is not announced")
        let first = WaitAnnouncement.text(previousBlocked: nil, rows: [old], lang: .en)
        #expect(first == nil, "the first scan is the baseline")
    }

    @Test func aWaitWithoutWordsSaysWhoAndInChinese() {
        let quiet = AgentRow(key: "pi|a", status: .needsYou(Block(kind: .waiting, sinceMs: now)))
        let text = WaitAnnouncement.text(previousBlocked: 0, rows: [quiet], lang: .en)
        #expect(text == "Pi needs you")
        let zh = WaitAnnouncement.text(previousBlocked: 0, rows: [waiting("claude|a", ask: "Bash: ls", since: now)], lang: .zh)
        #expect(zh == "Claude 需要你：Bash: ls")
    }

    /// A row's VoiceOver label says its time in whole words.
    @Test func aRowsSpokenTimeIsInFullUnits() {
        var row = waiting("claude|a", ask: "Bash: npm test", since: now - 4 * 60_000)
        row.task = "Fix the flaky test"
        let face = TrayRowModel.make(TrayRowModel.Input(row: row, lang: .en, nowMs: now))
        #expect(face.age == "4m", "the drawn time stays compact")
        #expect(face.accessibilityLabel.contains(L10n.duration(4 * 60, .en, spoken: true)), "\(face.accessibilityLabel)")
        #expect(!face.accessibilityLabel.contains("4m"), "\(face.accessibilityLabel)")
        var ran = AgentRow(key: "codex|b", status: .running(stalled: false))
        let young = TrayRowModel.rowTime(ran, facts: SessionFacts(turnStartMs: now - 20_000, lastEventMs: now - 20_000), nowMs: now, lang: .en, spoken: true)
        #expect(young == "now")
        ran.status = .yourTurn(sinceMs: now - 12 * 60_000)
        let ago = TrayRowModel.rowTime(ran, facts: SessionFacts(lastEventMs: now - 12 * 60_000), nowMs: now, lang: .en, spoken: true)
        let plain = ago.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(plain == "12 minutes ago")
    }
}

/// The hidden main menu routes the standard key equivalents; the
/// status item's menu is Open Pulse, Settings…, Quit Pulse.
@Suite("Main menu")
@MainActor
struct MainMenuTests {
    @Test func theMainMenuCarriesTheStandardKeys() {
        let menu = MainMenu.make(lang: .en)
        var keys: [String: Selector] = [:]
        for holder in menu.items {
            for item in holder.submenu?.items ?? [] where !item.keyEquivalent.isEmpty {
                if let action = item.action { keys[item.keyEquivalent + "|\(item.keyEquivalentModifierMask.rawValue)"] = action }
            }
        }
        let command = NSEvent.ModifierFlags.command.rawValue
        #expect(keys["w|\(command)"] == #selector(NSWindow.performClose(_:)), "⌘W closes Settings")
        #expect(keys["c|\(command)"] == #selector(NSText.copy(_:)))
        #expect(keys["a|\(command)"] == #selector(NSText.selectAll(_:)))
        #expect(keys["v|\(command)"] == #selector(NSText.paste(_:)))
        #expect(keys["q|\(command)"] == #selector(MainMenuActions.quit(_:)))
        #expect(keys[",|\(command)"] == #selector(MainMenuActions.settings(_:)))
        let zh = MainMenu.make(lang: .zh).items.map { $0.title }
        #expect(zh.contains(L10n.t(.menuEdit, .zh)))
    }
}

/// This turn's words: the row's "+2" and quiet plan, the detail page's Now
/// and This turn, the disclosed steps, the keys that disclose them and the
/// summary a person can copy.
@Suite("This turn")
struct TurnWordsTests {
    private func press(_ state: TrayKeys.State, _ keys: [TrayKeys.Key], rows: [TrayKeys.Row]) -> TrayKeys.Outcome {
        var outcome = TrayKeys.Outcome(state: state, effect: nil, handled: true)
        for key in keys { outcome = TrayKeys.reduce(outcome.state, key, rows: rows) }
        return outcome
    }

    /// Several tools going at once: the row says the newest and how many
    /// others; the plan the agent reported this turn is a quiet "3/7".
    @Test func theRowSaysParallelToolsAndThePlan() {
        let row = SurfaceFixtures.rowModel(SurfaceFixtures.rowParallelPlan(), lang: .en)
        #expect(row.secondLine?.kind == .now)
        #expect(row.secondLine?.text == "Now: bash · npm test · 3m +2")
        #expect(row.planProgress == "3/7")
        #expect(row.accessibilityLabel.contains("plan 3/7"))
        let zh = SurfaceFixtures.rowModel(SurfaceFixtures.rowParallelPlan(), lang: .zh)
        #expect(zh.secondLine?.text == "当前：bash · npm test · " + L10n.duration(3 * 60, .zh) + " +2")
    }

    /// The plan is said only on a live row, only when it was reported this
    /// turn.
    @Test func thePlanIsOnlyThisTurnsOnALiveRow() {
        var sample = SurfaceFixtures.rowParallelPlan()
        sample.row.status = .yourTurn(sinceMs: SurfaceFixtures.nowMs - 60_000)
        #expect(SurfaceFixtures.rowModel(sample, lang: .en).planProgress == nil, "a finished turn's row says no plan")
        var older = SurfaceFixtures.rowParallelPlan()
        older.facts.turnStartMs = SurfaceFixtures.nowMs - 60_000
        #expect(SurfaceFixtures.rowModel(older, lang: .en).planProgress == nil, "an earlier turn's plan is not this turn's")
        let one = SurfaceFixtures.rowModel(SurfaceFixtures.rowLiveTool(), lang: .en)
        #expect(one.secondLine?.text == "Now: bash · npm test · 3m", "one tool: no count")
        #expect(one.planProgress == nil)
    }

    /// Now: every tool still going with its own clock, newest first, and
    /// the subagent whose start was heard and whose end was not.
    @Test func theDetailSaysWhatGoesOnNow() {
        let detail = SurfaceFixtures.detail(SurfaceFixtures.rowTurnDigest(), lang: .en)
        #expect(detail.now == [
            "Bash · swift build -c release · 1m",
            "Bash · swift test · 3m",
            "Subagent · Explore · 3 steps",
        ])
        for item in detail.now {
            #expect(!item.lowercased().contains("running"), "\(item)")
        }
        let ended = SurfaceFixtures.detail(SurfaceFixtures.rowFailedTurn(), lang: .en)
        #expect(ended.now.isEmpty, "only while the turn is live")
    }

    /// This turn: each fact only when known — the clock and steps, the
    /// prompt that is not the title, the main agent's tools, the files
    /// relative to the folder, the skill, the MCP server, the subagent, the
    /// plan, how the session started.
    @Test func theDetailSaysThisTurn() {
        let detail = SurfaceFixtures.detail(SurfaceFixtures.rowTurnDigest(), lang: .en)
        #expect(detail.turnHeading == "This turn")
        let pairs = detail.turn.map { "\($0.label): \($0.value)" }
        #expect(pairs == [
            "This turn: 14m · 12 steps (1 failed)",
            "Prompt: Make the jitter configurable and test it",
            "Tools: Edit 4 · Read 1 · TodoWrite 1 · Skill 1 · …",
            "Files: Sources/Upload/Queue.swift\nSources/Upload/Backoff.swift\nTests/UploadTests/BackoffTests.swift",
            "Skills: swift-testing",
            "MCP: github",
            "Subagents: 1 · Explore",
            "Plan: 3/7 · Write the backoff tests",
            "Started: Resumed session",
        ])
        let files = detail.turn.first { $0.label == "Files" }
        #expect(files?.multiline == true)
        #expect(detail.canCopySummary)
        let zh = SurfaceFixtures.detail(SurfaceFixtures.rowTurnDigest(), lang: .zh)
        let zhPairs = zh.turn.map { "\($0.label)：\($0.value)" }
        #expect(zhPairs.first == "本轮：" + L10n.duration(14 * 60, .zh) + " · 12 步（1 步失败）")
        #expect(zhPairs.contains("子代理：1 个 · Explore"))
        #expect(zhPairs.contains("开始：恢复的会话"))
        #expect(zh.turnHeading == "本轮")
        #expect(L10n.t(.detailNowHeading, .zh) == "正在进行")
    }

    /// More than five files: five, then "+N"; a finished turn says its
    /// steps without a clock, under "Last turn", and an ended session why.
    @Test func aFinishedTurnAndManyFiles() {
        var sample = SurfaceFixtures.rowTurnDigest()
        sample.row.status = .recent(.ended(atMs: SurfaceFixtures.nowMs - 60_000))
        sample.facts.endReason = "exitAtPrompt"
        for index in 0..<4 { sample.facts.digest.addFiles(["/Users/me/code/app/Sources/F\(index).swift"]) }
        let detail = SurfaceFixtures.detail(sample, lang: .en)
        #expect(detail.turnHeading == "Last turn")
        #expect(detail.now.isEmpty)
        let clock = detail.turn.first { $0.label == "This turn" }
        #expect(clock?.value == "12 steps (1 failed)", "no clock against now for a turn that is over")
        let files = detail.turn.first { $0.label == "Files" }
        #expect(files?.value.split(separator: "\n").last == "+2")
        let ended = detail.turn.first { $0.label == "Ended" }
        #expect(ended?.value == "Exited at its prompt")
        #expect(TrayRowModel.startSourceText("", lang: .en) == nil, "a plain start is not said"); #expect(StartSource.normalize("startup") == "")
        #expect(TrayRowModel.startSourceText("clear", lang: .zh) == "/clear 之后")
    }

    /// The timeline discloses the steps behind each run: each step's
    /// target relative to the folder, a failure marked, its duration.
    @Test func theTimelineDisclosesARunsSteps() throws {
        let folded = SurfaceFixtures.detailTimeline(lang: .en)
        #expect(!folded.stepsShown)
        let open = SurfaceFixtures.detail(SurfaceFixtures.rowTimeline(), lang: .en, disclosed: true)
        #expect(open.stepsShown)
        let first = try #require(open.timeline.first { $0.effect == "Read · Edit ×3" })
        let texts = first.steps.map { $0.text }
        #expect(texts == [
            "Read · Sources/Upload/Queue.swift",
            "Edit · Sources/Upload/Queue.swift",
            "Edit · Sources/Upload/Queue.swift",
            "Edit · Sources/Upload/Queue.swift",
        ])
        let failedRun = try #require(open.timeline.first { $0.effect == "Edit · Bash · 1 failed" })
        let failedTexts = failedRun.steps.map { $0.text }
        #expect(failedTexts == ["Edit · Sources/Upload/Backoff.swift", "Bash · swift test · failed · 2.3s"])
        #expect(failedRun.steps.last?.failed == true)
        let single = try #require(open.timeline.first)
        #expect(single.steps.isEmpty, "a single step has nothing to disclose")
        let step = SessionBook.Step(tool: "Edit", target: "/Users/me/code/app/Sources/App.swift", ms: 0, tookMs: 1_200)
        let zh = TrayRowModel.stepDetailText(step, cwd: "/Users/me/code/app", home: "/Users/me", lang: .zh)
        #expect(zh == "Edit · Sources/App.swift · 1.2秒")
        let outside = TitleHeuristics.relativePath("/Users/me/notes/a.md", cwd: "/Users/me/code/app", home: "/Users/me")
        #expect(outside == "~/notes/a.md")
    }

    /// → (or Space) on the detail page discloses the steps — only when its
    /// timeline has a run; ← hides them before it goes back; Esc goes back
    /// at once; a page opens folded.
    @Test func keysDiscloseTheSteps() {
        let rows = [TrayKeys.Row(key: "a", discloses: true), TrayKeys.Row(key: "b")]
        let open = TrayKeys.State(selected: "a", detail: "a")
        let shown = press(open, [.right], rows: rows)
        #expect(shown.state.disclosed)
        #expect(shown.state.detail == "a")
        let space = press(open, [.space], rows: rows)
        #expect(space.state.disclosed)
        let hidden = press(shown.state, [.left], rows: rows)
        #expect(!hidden.state.disclosed)
        #expect(hidden.state.detail == "a", "← hides the steps first")
        let back = press(hidden.state, [.left], rows: rows)
        #expect(back.state.detail == nil)
        let escape = press(shown.state, [.escape], rows: rows)
        #expect(escape.state.detail == nil)
        #expect(!escape.state.disclosed)
        let nothing = press(TrayKeys.State(selected: "b", detail: "b"), [.right], rows: rows)
        #expect(!nothing.state.disclosed, "no run, nothing to disclose")
        let reopened = press(escape.state, [.right], rows: rows)
        #expect(reopened.state.detail == "a")
        #expect(!reopened.state.disclosed, "a page opens folded")
        let normalized = TrayKeys.normalize(TrayKeys.State(selected: "a", detail: nil, disclosed: true), rows: rows)
        #expect(!normalized.disclosed)
    }

    /// The summary: the turn in plain text, in the interface's language —
    /// content the person asked for (unlike the content-free report).
    @Test func theSummarySaysTheTurn() {
        let sample = SurfaceFixtures.rowTurnDigest()
        let text = TurnSummary.text(row: sample.row, facts: sample.facts, lang: .en, nowMs: SurfaceFixtures.nowMs)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "Add retry with jitter to the upload queue")
        #expect(lines.dropFirst().first?.hasPrefix("Claude") == true)
        for expected in [
            "Prompt: Make the jitter configurable and test it",
            "This turn: 14m · 12 steps (1 failed)",
            "Tools: Edit 4 · Read 1 · TodoWrite 1 · Skill 1 · github · search_issues 1 · Bash 1",
            "Files:",
            "  Sources/Upload/Queue.swift",
            "  Tests/UploadTests/BackoffTests.swift",
            "Skills: swift-testing",
            "MCP: github",
            "Subagents: 1 · Explore",
            "Plan: 3/7 · Write the backoff tests",
        ] {
            #expect(lines.contains(expected), "\(expected)")
        }
        let quoted = lines.contains { $0.hasPrefix("Last message") }
        #expect(!quoted, "while the turn goes on, the last words are an earlier turn's")
        let zh = TurnSummary.text(row: sample.row, facts: sample.facts, lang: .zh, nowMs: SurfaceFixtures.nowMs)
        #expect(zh.contains("提示：Make the jitter configurable and test it"))
        #expect(zh.contains("技能：swift-testing"))
        var done = sample
        done.row.status = .yourTurn(sinceMs: SurfaceFixtures.nowMs - 60_000)
        done.facts.lastWords = "Jitter is configurable.\nTests pass."
        let finished = TurnSummary.text(row: done.row, facts: done.facts, lang: .en, nowMs: SurfaceFixtures.nowMs)
        #expect(finished.contains("Last message: Jitter is configurable.\n"))
        #expect(finished.contains("This turn: 12 steps (1 failed)"))
    }
}

/// The detail page shows the newest few entries of its timeline; → (or
/// "Show all") shows every one with the steps behind each run.
@Suite("Detail timeline preview")
struct DetailTimelinePreviewTests {
    @Test func theTimelineIsPreviewedUntilExpanded() {
        let folded = SurfaceFixtures.detailTimeline(lang: .en)
        if folded.timeline.count > DetailModel.timelinePreview {
            #expect(folded.visibleTimeline.count == DetailModel.timelinePreview)
            #expect(folded.hiddenEntries == folded.timeline.count - DetailModel.timelinePreview)
        } else {
            #expect(folded.hiddenEntries == 0)
        }
        #expect(!folded.expanded)
        var open = folded
        open.expanded = true
        #expect(open.visibleTimeline == open.timeline)
        #expect(open.hiddenEntries == 0)
    }
}

/// The copy's two standing rules, over every key in both languages: a why
/// is said in plain words (never "hook"), and a step is a past step (never
/// "running" or "正在"). Tested on the strings, not grepped from source.
@Suite("Copy rules")
struct CopyRuleTests {
    @Test func aWhyNeverSaysHookAndAStepNeverSaysRunning() {
        for key in L10n.Key.allCases {
            let name = String(describing: key)
            let values = [L10n.t(key, .en), L10n.t(key, .zh)]
            if name.hasPrefix("explain") || name.hasPrefix("step") {
                for value in values {
                    #expect(!value.lowercased().contains("hook"), "\(name): \(value)")
                }
            }
            if name.hasPrefix("step") {
                for value in values {
                    #expect(!value.contains("running") && !value.contains("Running") && !value.contains("正在"), "\(name): \(value)")
                }
            }
        }
    }
}

/// "Group the tray by project": each project together, where its first row
/// was, rows in the order they came; a heading wherever the project changes.
@Suite("Group by project")
struct GroupByProjectTests {
    private func row(_ id: String, _ cwd: String) -> AgentRow {
        var row = AgentRow(key: SessionKey(.claude, id))
        row.cwd = cwd
        return row
    }

    @Test func groupsKeepTheirFirstPlaceAndTheirOrder() {
        let rows = [row("a", "/w/app"), row("b", "/w/site"), row("c", "/w/app"), row("d", "/w/site"), row("e", "/w/lib")]
        let grouped = TrayOrder.groupedByProject(rows).map { $0.key }
        #expect(grouped == [SessionKey(.claude, "a"), SessionKey(.claude, "c"), SessionKey(.claude, "b"),
                            SessionKey(.claude, "d"), SessionKey(.claude, "e")])
        let again = TrayOrder.groupedByProject(TrayOrder.groupedByProject(rows)).map { $0.key }
        #expect(again == grouped, "stable")
        let regrouped = TrayOrder.groupedByProject(rows)
        let starts = regrouped.indices.filter { TrayOrder.startsGroup(regrouped, at: $0) }
        #expect(starts == [0, 2, 4])
        #expect(!TrayOrder.startsGroup(regrouped, at: 9))
    }

    @Test func trayKeysSupportTabJumpAndWatchTurn() {
        let rows = [
            TrayKeys.Row(key: "w1", blocked: true, canFocus: true, canWatch: true),
            TrayKeys.Row(key: "w2", blocked: true, canFocus: false, canWatch: true),
            TrayKeys.Row(key: "r1", blocked: false, canFocus: true, canWatch: true),
        ]
        #expect(TrayKeys.key(keyCode: 48, characters: "\t", command: false) == .tab)
        #expect(TrayKeys.key(keyCode: 18, characters: "1", command: true) == .jump(1))
        #expect(TrayKeys.key(keyCode: 11, characters: "b", command: true) == .watchTurn)

        let tab1 = TrayKeys.reduce(TrayKeys.State(selected: "w1"), .tab, rows: rows)
        #expect(tab1.state.selected == "w2")
        let tab2 = TrayKeys.reduce(tab1.state, .tab, rows: rows)
        #expect(tab2.state.selected == "w1", "wraps around blocked rows")

        let jump1 = TrayKeys.reduce(TrayKeys.State(selected: "r1"), .jump(1), rows: rows)
        #expect(jump1.state.selected == "w1")
        #expect(jump1.effect == .focus("w1"))

        let jump2 = TrayKeys.reduce(TrayKeys.State(selected: "r1"), .jump(2), rows: rows)
        #expect(jump2.state.detail == "w2", "no handle opens detail")

        let watch = TrayKeys.reduce(TrayKeys.State(selected: "r1"), .watchTurn, rows: rows)
        #expect(watch.effect == .watchTurn("r1"))
    }

    @Test func groupedRowHidesDuplicateProjectAndDismissedWaitExplainsItself() {
        var sample = SurfaceFixtures.rowRunning()
        sample.row.cwd = "/Users/me/code/app"
        let grouped = TrayRowModel.make(TrayRowModel.Input(
            row: sample.row, facts: sample.facts, lang: .en, nowMs: SurfaceFixtures.nowMs,
            hideProject: true, watching: true
        ))
        #expect(grouped.project == "")
        #expect(grouped.watchingTurn)
        var dismissed = sample.row
        dismissed.status = .recent(.dismissedWait)
        #expect(TrayRowModel.why(dismissed, facts: sample.facts, lang: .en, nowMs: SurfaceFixtures.nowMs).hasPrefix("Ignored wait"))
        #expect(TrayRowModel.why(dismissed, facts: sample.facts, lang: .zh, nowMs: SurfaceFixtures.nowMs).hasPrefix("已忽略等待"))
    }

    @Test func trayFilterDirectJumpAndMenuBarDensityWorkPurely() {
        var r1 = AgentRow(key: "claude|a", status: .needsYou(Block(kind: .permission, ask: "Bash: swift test", sinceMs: 100)))
        r1.cwd = "/Users/me/code/Pulse"
        r1.branch = "feat/auth"
        r1.task = "Add OAuth"
        var r2 = AgentRow(key: "codex|b", status: .needsYou(Block(kind: .question, ask: "Pick DB", sinceMs: 200)))
        r2.cwd = "/Users/me/code/Pulse"
        r2.branch = "main"
        var r3 = AgentRow(key: "cursor|c", status: .yourTurn(sinceMs: 300))
        r3.cwd = "/Users/me/code/Api"
        r3.branch = "fix/cors"

        // Multi-branch detection & DetailModel branch fact.
        #expect(TrayRowModel.multiBranchProjects(in: [r1, r2, r3]) == ["Pulse"])
        let rowFace = TrayRowModel.make(TrayRowModel.Input(
            row: r1, lang: .en, nowMs: 500, showBranch: true
        ))
        #expect(rowFace.branch == "feat/auth")
        let detail = DetailModel.make(row: r1, lang: .en, nowMs: 500)
        #expect(detail.facts.contains { $0.label == "Branch" && $0.value == "feat/auth" })

        // Filter matches branch, project, agent, ask, status, and multi-token AND.
        #expect(TrayFilter.matches(r1, query: "feat/auth"))
        #expect(TrayFilter.matches(r1, query: "pulse claude swift"))
        #expect(!TrayFilter.matches(r1, query: "codex"))
        #expect(TrayFilter.matches(r3, query: "done api"))

        // Search keybindings (`/` and `⌘F`).
        #expect(TrayKeys.key(keyCode: 44, characters: "/", command: false) == .search)
        #expect(TrayKeys.key(keyCode: 3, characters: "f", command: true) == .search)
        let searchOutcome = TrayKeys.reduce(TrayKeys.State(selected: r1.key), .search, rows: [TrayKeys.Row(r1)])
        #expect(searchOutcome.effect == .toggleFilter)

        // Cycling direct jump: oldest first, then cycles within 15s or when frontmost.
        let first = DirectJump.pick(rows: [r1, r2, r3], nowMs: 1_000)
        #expect(first?.key == r1.key)
        let second = DirectJump.pick(rows: [r1, r2, r3], lastJumped: r1.key, lastJumpedAtMs: 1_000, nowMs: 5_000)
        #expect(second?.key == r2.key)
        let wrapped = DirectJump.pick(rows: [r1, r2, r3], lastJumped: r2.key, lastJumpedAtMs: 5_000, nowMs: 8_000)
        #expect(wrapped?.key == r1.key)
        let skipFront = DirectJump.pick(rows: [r1, r2, r3], frontmost: { $0.key == r1.key }, nowMs: 50_000)
        #expect(skipFront?.key == r2.key)

        // Menu bar density modes.
        let compact = TrayState.assemble(rows: [r1], context: TrayState.Context(nowMs: 120_000, menuBarStyle: .compact))
        #expect(compact.snapshot.title == "")
        let running = AgentRow(key: "claude|run", status: .running(stalled: false))
        let countsOnly = TrayState.assemble(rows: [running, r3], context: TrayState.Context(nowMs: 120_000, menuBarStyle: .counts))
        #expect(countsOnly.snapshot.title == "1 · ✓1")
        let minimal = TrayState.assemble(rows: [running, r3], context: TrayState.Context(nowMs: 120_000, menuBarStyle: .minimal))
        #expect(minimal.snapshot.title == "")
    }

    @Test func piHeadlessGhostSuppressionTtyOwnershipHiddenRowsAndQuietTooltip() throws {
        let now: Int64 = 1_800_000_000_000
        var book = SessionBook()
        // Hooked Pi session in $HOME (so process hit has cwd == "") with pid 0 but same TTY.
        book.apply(AttentionRecord(
            agent: .pi, kind: .working, ms: now - 5_000, message: "Refactor parser",
            session: "pi-live", cwd: "/Users/me", pid: 0, landing: "tty:/dev/ttys004", event: "message_start"
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .claude, kind: .start, ms: now - 120_000, session: "old-claude",
            cwd: "/Users/me/code/app", event: "SessionStart"
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .claude, kind: .end, ms: now - 60_000, session: "old-claude",
            cwd: "/Users/me/code/app", event: "SessionEnd"
        ), nowMs: now)

        let headlessPi = AgentProcesses.Hit(agent: .pi, pid: 5001, cwd: "", tty: "")
        let sameTtyPi = AgentProcesses.Hit(agent: .pi, pid: 5002, cwd: "", tty: "ttys004")
        let otherInteractivePi = AgentProcesses.Hit(agent: .pi, pid: 5003, cwd: "/Users/me/code/web", branch: "feat/ui", tty: "ttys009")

        let state = TrayState.project(
            book: book,
            processes: [headlessPi, sameTtyPi, otherInteractivePi],
            context: TrayState.Context(nowMs: now, quietRemaining: "25m")
        )
        // Headless retitled Pi is dropped; same-TTY Pi is owned by pi-live; other interactive Pi keeps its branch.
        #expect(state.rows.map(\.key) == [SessionKey(.pi, "pi-live"), SessionKey.process(.pi, pid: 5003), SessionKey(.claude, "old-claude")])
        #expect(state.rows.first(where: { $0.isProcessOnly })?.branch == "feat/ui")
        #expect(state.snapshot.tooltip.contains("Quiet · 25m"))

        // Hiding a recent or process-only row removes it cleanly; recent row menu offers Hide.
        let recentRow = try #require(state.rows.first { $0.key == SessionKey(.claude, "old-claude") })
        let rowModel = TrayRowModel.make(TrayRowModel.Input(row: recentRow, lang: .en, nowMs: now))
        #expect(rowModel.menu.contains { $0.action == .hide })

        let hidden = TrayState.project(
            book: book,
            processes: [headlessPi, sameTtyPi, otherInteractivePi],
            context: TrayState.Context(
                nowMs: now,
                hiddenKeys: [SessionKey(.claude, "old-claude"), SessionKey.process(.pi, pid: 5003)]
            )
        )
        #expect(hidden.rows.map(\.key) == [SessionKey(.pi, "pi-live")])
    }

    @Test func floatingBeaconConflictRadarStatusCliAndWorktreeRoot() throws {
        let now: Int64 = 1_800_000_000_000
        var book = SessionBook()
        // Two active sessions editing the exact same file concurrently (one relative, one absolute).
        book.apply(AttentionRecord(
            agent: .claude, kind: .working, ms: now - 180_000, message: "Refactor auth",
            session: "c1", cwd: "/Users/me/code/Pulse", event: "UserPromptSubmit"
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .claude, kind: .tool, ms: now - 120_000, message: "Sources/Auth.swift",
            session: "c1", cwd: "/Users/me/code/Pulse", tool: "Edit", event: "PostToolUse", category: .edit
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .claude, kind: .permission, ms: now - 90_000, message: "Bash: swift test",
            session: "c1", cwd: "/Users/me/code/Pulse", tool: "Bash", event: "PermissionRequest"
        ), nowMs: now)

        book.apply(AttentionRecord(
            agent: .codex, kind: .working, ms: now - 150_000, message: "Add OAuth",
            session: "x1", cwd: "/Users/me/code/Pulse", event: "UserPromptSubmit"
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .codex, kind: .tool, ms: now - 60_000, message: "/Users/me/code/Pulse/Sources/Auth.swift",
            session: "x1", cwd: "/Users/me/code/Pulse", tool: "apply_patch", event: "PostToolUse",
            category: .edit, meta: LineMeta(files: ["Sources/Auth.swift"])
        ), nowMs: now)

        let state = TrayState.project(book: book, processes: [], context: TrayState.Context(nowMs: now))
        // File Conflict Radar detects the concurrent edit on both live sessions.
        #expect(state.conflicts[SessionKey(.claude, "c1")]?.map(\.displayName) == ["Auth.swift"])
        #expect(state.conflicts[SessionKey(.codex, "x1")]?.map(\.displayName) == ["Auth.swift"])
        let claudeRow = try #require(state.rows.first { $0.key == SessionKey(.claude, "c1") })
        #expect(claudeRow.conflictingFiles == ["Auth.swift"])

        // TrayRowModel shows a quiet conflict icon + code-style command ask; DetailModel shows conflict warning.
        let rowModel = TrayRowModel.make(TrayRowModel.Input(row: claudeRow, lang: .en, nowMs: now))
        #expect(rowModel.conflictBadge == "Auth.swift")
        #expect(rowModel.secondLine?.isCode == true)
        let detail = DetailModel.make(row: claudeRow, lang: .en, nowMs: now)
        #expect(detail.conflictWarning?.contains("Auth.swift") == true)

        // Floating Waiting Beacon appears only when blocked; it never shows the ask itself.
        let beacon = try #require(BeaconModel.make(rows: state.rows, lang: .en, nowMs: now, quiet: true))
        #expect(beacon.blockedCount == 1)
        #expect(beacon.primaryKey == SessionKey(.claude, "c1"))
        #expect(!beacon.headline.contains("swift test"), "the session's task or the kind of wait, never the command it asks to run")
        #expect(!beacon.accessibilityLabel.contains("swift test"))
        #expect(beacon.waitAge == "1m")
        #expect(beacon.quiet)
        let runningOnly = state.rows.filter { !$0.isBlocked }
        #expect(BeaconModel.make(rows: runningOnly, lang: .en, nowMs: now) == nil)

        // StatusCLI renders plain, tmux, and valid JSON cleanly — the lamp, not the radar.
        let plain = StatusCLI.render(state, format: .plain, nowMs: now)
        #expect(plain.contains("waiting=1"))
        #expect(plain.contains("running=1"))
        #expect(!plain.contains("conflicts"))
        let tmux = StatusCLI.render(state, format: .tmux, nowMs: now)
        #expect(tmux.contains("#[fg=red]● 1#[default]"))
        #expect(!tmux.contains("⚠"))
        let jsonText = StatusCLI.render(state, format: .json, nowMs: now)
        let json = try #require(JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any])
        #expect(json["lamp"] as? String == "waiting")
        #expect(json["schema"] as? Int == StatusCLI.schema)
        #expect(json["conflicts"] == nil)
        #expect(json["health"] == nil, "no health was read")

        // GitBranch.worktreeRoot resolves nested subdirectories to the repo root.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-root-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let repo = tmp.appendingPathComponent("repo", isDirectory: true)
        let nested = repo.appendingPathComponent("packages/web/src", isDirectory: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        #expect(GitBranch.worktreeRoot(cwd: nested.path) == repo.standardizedFileURL.path)
    }

    @Test func v40ApexSanitizerTitlesKeysConflictPeersAndBeaconPreview() throws {
        // 1. ContentSanitizer redacts DB URIs, cloud/package tokens, and compact JWTs.
        let pg = ContentSanitizer.redact("psql postgres://admin:s3cr3tPass@db.internal:5432/prod")
        #expect(!pg.contains("s3cr3tPass"))
        #expect(pg.contains("postgres://admin:••••@db.internal:5432/prod"))

        let redis = ContentSanitizer.redact("redis-cli -u rediss://:myredispass@cache.example.com:6379")
        #expect(!redis.contains("myredispass"))
        #expect(redis.contains("rediss://:••••@cache.example.com:6379"))

        // Assemble synthetic test fixtures dynamically so static secret scanners don't false-positive.
        let googleTok = "AIza" + "SyDummyKey1234567890123456789012345"
        let npmTok = "npm_" + "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"
        let stripeTok = "sk_" + "live_" + "1234567890abcdefghijklmnop"
        let awsTok = "ASIA" + "IOSFODNN7EXAMPLE"
        let jwtTok = "eyJ" + "hbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." + "eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        let tokens = ContentSanitizer.redact(
            "GOOGLE=\(googleTok) NPM=\(npmTok) STRIPE=\(stripeTok) AWS=\(awsTok) JWT=\(jwtTok)"
        )
        #expect(!tokens.contains(googleTok))
        #expect(!tokens.contains(npmTok))
        #expect(!tokens.contains(stripeTok))
        #expect(!tokens.contains(awsTok))
        #expect(!tokens.contains(jwtTok))

        // 2. TitleHeuristics extracts <user_request> and strips modern IDE/harness tags.
        let wrapped = """
        <t3_code_instructions>Internal harness instructions that should not become the title.</t3_code_instructions>
        <ide_opened_file>/Users/me/code/Pulse/Package.swift</ide_opened_file>
        <user_request>Fix the Zellij outer iTerm tab focus</user_request>
        """
        #expect(TitleHeuristics.promptTitle(wrapped) == "Fix the Zellij outer iTerm tab focus")

        let strippedOnly = "<runtime_info>os=macos</runtime_info><ide_selection>foo</ide_selection>Audit sanitizer rules"
        #expect(TitleHeuristics.promptTitle(strippedOnly) == "Audit sanitizer rules")

        // 3. TrayKeys supports ⇧Tab backward wait cycling and ⌘K search.
        #expect(TrayKeys.key(keyCode: 48, characters: "\t", command: false, shift: true) == .shiftTab)
        #expect(TrayKeys.key(keyCode: 40, characters: "k", command: true, shift: false) == .search)
        let k1 = SessionKey(.claude, "b1")
        let k2 = SessionKey(.claude, "b2")
        let k3 = SessionKey(.codex, "r1")
        let keyRows = [
            TrayKeys.Row(key: k1, blocked: true, canFocus: true),
            TrayKeys.Row(key: k2, blocked: true, canFocus: true),
            TrayKeys.Row(key: k3, blocked: false, canFocus: true),
        ]
        var ks = TrayKeys.State(selected: k1)
        ks = TrayKeys.reduce(ks, .shiftTab, rows: keyRows).state
        #expect(ks.selected == k2, "⇧Tab wraps backward to the last blocked row")
        ks = TrayKeys.reduce(ks, .shiftTab, rows: keyRows).state
        #expect(ks.selected == k1, "⇧Tab moves backward through blocked rows")

        // 4. ConflictPeer population, non-crowding row tooltip, second-line fallback, and Beacon preview.
        let now: Int64 = 1_800_000_000_000
        var book = SessionBook()
        book.apply(AttentionRecord(
            agent: .claude, kind: .working, ms: now - 120_000, message: "Harden auth",
            session: "c1", cwd: "/Users/me/code/Pulse", event: "UserPromptSubmit"
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .claude, kind: .tool, ms: now - 60_000, message: "Sources/Auth.swift",
            session: "c1", cwd: "/Users/me/code/Pulse", tool: "Edit", event: "PostToolUse", category: .edit
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .codex, kind: .working, ms: now - 100_000, message: "Refactor login",
            session: "x1", cwd: "/Users/me/code/Pulse", event: "UserPromptSubmit"
        ), nowMs: now)
        book.apply(AttentionRecord(
            agent: .codex, kind: .tool, ms: now - 50_000, message: "Sources/Auth.swift",
            session: "x1", cwd: "/Users/me/code/Pulse", tool: "apply_patch", event: "PostToolUse",
            category: .edit, meta: LineMeta(files: ["Sources/Auth.swift"])
        ), nowMs: now)

        let state = TrayState.project(book: book, processes: [], context: TrayState.Context(nowMs: now))
        let claudeRow = try #require(state.rows.first { $0.key == SessionKey(.claude, "c1") })
        #expect(claudeRow.conflictPeers.count == 1)
        #expect(claudeRow.conflictPeers.first?.key == SessionKey(.codex, "x1"))
        #expect(claudeRow.conflictPeers.first?.label == "Refactor login")

        let rowModel = TrayRowModel.make(TrayRowModel.Input(row: claudeRow, lang: .en, nowMs: now))
        #expect(rowModel.conflictTooltip?.contains("Auth.swift") == true)
        #expect(rowModel.secondLine?.text.contains("Auth.swift") != true, "the radar is the icon and the detail page, not the second line")

        let detail = DetailModel.make(row: claudeRow, lang: .en, nowMs: now)
        #expect(detail.conflictPeers.count == 1)
        #expect(detail.conflictPeers.first?.agent == .codex)

        let preview = BeaconModel.preview(lang: .en)
        #expect(preview.isPreview)
        #expect(preview.blockedCount == 2)
        #expect(preview.queueIndex == 1)
        #expect(preview.accessibilityLabel.contains(preview.agent.displayName))
    }
}

/// The conflict radar says only what the live turns prove; the beacon keeps
/// away while quiet mode is on and never shows the ask; `--status` carries
/// its schema and the hooks' health; the git walk never borrows home's repo.
@Suite("Calibrate")
struct CalibrateTrayTests {
    let now: Int64 = 1_800_000_000_000

    private func prompt(_ agent: AgentID, _ session: String, at ms: Int64, _ words: String = "Work") -> AttentionRecord {
        AttentionRecord(agent: agent, kind: .working, ms: ms, message: words, session: session,
                        cwd: "/Users/me/code/Pulse", event: "UserPromptSubmit")
    }

    private func edit(_ agent: AgentID, _ session: String, _ file: String, at ms: Int64) -> AttentionRecord {
        AttentionRecord(agent: agent, kind: .tool, ms: ms, message: file, session: session,
                        cwd: "/Users/me/code/Pulse", tool: "Edit", event: "PostToolUse",
                        category: .edit, meta: LineMeta(files: [file]))
    }

    @Test func anEarlierTurnsFilesAreNotAConflict() {
        var book = SessionBook()
        book.apply(prompt(.claude, "a", at: now - 400_000), nowMs: now)
        book.apply(edit(.claude, "a", "Sources/Auth.swift", at: now - 390_000), nowMs: now)
        // A new turn: the files of the last one are not this one's.
        book.apply(prompt(.claude, "a", at: now - 100_000), nowMs: now)
        book.apply(edit(.claude, "a", "Sources/Other.swift", at: now - 90_000), nowMs: now)
        book.apply(prompt(.codex, "b", at: now - 80_000), nowMs: now)
        book.apply(edit(.codex, "b", "Sources/Auth.swift", at: now - 60_000), nowMs: now)
        #expect(book.sessions[SessionKey(.claude, "a")]?.changedFiles == ["Sources/Other.swift"])
        #expect(SessionConflicts.detect(in: book, nowMs: now).isEmpty)

        // The same file in both live turns is one.
        book.apply(edit(.claude, "a", "Sources/Auth.swift", at: now - 30_000), nowMs: now)
        let conflicts = SessionConflicts.detect(in: book, nowMs: now)
        #expect(conflicts[SessionKey(.claude, "a")]?.map(\.displayName) == ["Auth.swift"])
        #expect(conflicts[SessionKey(.codex, "b")]?.map(\.displayName) == ["Auth.swift"])
    }

    @Test func aFinishedTurnEditsNothingConcurrently() {
        var book = SessionBook()
        book.apply(prompt(.claude, "a", at: now - 200_000), nowMs: now)
        book.apply(edit(.claude, "a", "Sources/Auth.swift", at: now - 190_000), nowMs: now)
        book.apply(AttentionRecord(agent: .claude, kind: .turn, ms: now - 180_000, session: "a",
                                   cwd: "/Users/me/code/Pulse", event: "Stop"), nowMs: now)
        book.apply(prompt(.codex, "b", at: now - 80_000), nowMs: now)
        book.apply(edit(.codex, "b", "Sources/Auth.swift", at: now - 60_000), nowMs: now)
        #expect(SessionConflicts.detect(in: book, nowMs: now).isEmpty, "an unseen finished turn is not a concurrent edit")
    }

    @Test func theBeaconKeepsAwayInQuietMode() {
        func visible(enabled: Bool = true, quiet: Bool = false, trayOpen: Bool = false,
                     fixture: Bool = false, anyBlocked: Bool = true, preview: Bool = false) -> Bool {
            BeaconModel.isVisible(enabled: enabled, quiet: quiet, trayOpen: trayOpen,
                                  fixture: fixture, anyBlocked: anyBlocked, preview: preview)
        }
        #expect(visible())
        #expect(!visible(quiet: true), "quiet mode snoozes the pill like the banners")
        #expect(!visible(enabled: false))
        #expect(!visible(trayOpen: true))
        #expect(!visible(anyBlocked: false))
        #expect(!visible(fixture: true))
        #expect(visible(enabled: false, quiet: true, anyBlocked: false, preview: true), "a preview is asked for")
        #expect(!PulseSettings().floatingBeacon, "off until the person turns it on")
    }

    @Test func theBeaconNamesItsOwnAgent() {
        var book = SessionBook()
        book.apply(prompt(.codex, "x", at: now - 120_000, "Port the cache"), nowMs: now)
        book.apply(AttentionRecord(agent: .opencode, kind: .permission, ms: now - 90_000,
                                   message: "bash: rm -rf build", session: "o", cwd: "/w",
                                   event: "permission.asked"), nowMs: now)
        let state = TrayState.project(book: book, processes: [], context: TrayState.Context(nowMs: now))
        let beacon = try? #require(BeaconModel.make(rows: state.rows, lang: .en, nowMs: now))
        #expect(beacon?.agent == .opencode)
        #expect(beacon?.accessibilityLabel.contains("OpenCode") == true)
        #expect(beacon?.accessibilityLabel.contains("Claude") == false)
        #expect(beacon?.headline.contains("rm -rf") == false, "the ask stays off a pill every Space and screen share can see")
    }

    @Test func statusJSONCarriesItsSchemaAndTheHooksHealth() throws {
        var health = StatusCLI.Health()
        health.logBytes = 2048
        health.rotated = true
        health.snapshot = true
        StatusCLI.note(AttentionRecord(agent: .claude, kind: .working, ms: now - 42_000, session: "c",
                                       event: "UserPromptSubmit", seq: 7), into: &health)
        StatusCLI.note(AttentionRecord(agent: .claude, kind: .ignored, ms: now - 9_000,
                                       message: PulseHookReceiver.Ignored.notInstalled.rawValue,
                                       event: "PreCompact", seq: 9), into: &health)
        StatusCLI.note(AttentionRecord(agent: .claude, kind: .dismiss, ms: now - 1_000, session: "c", seq: 10), into: &health)
        #expect(health.logSeq == 10)
        #expect(health.agents[.claude]?.lastEventMs == now - 9_000, "a dismiss is Pulse's own, not the hook")

        let state = TrayState.project(book: SessionBook(), processes: [], context: TrayState.Context(nowMs: now))
        let text = StatusCLI.render(state, format: .json, nowMs: now, health: health)
        let json = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(json["schema"] as? Int == StatusCLI.schema)
        let h = try #require(json["health"] as? [String: Any])
        #expect(h["logBytes"] as? Int == 2048)
        #expect(h["rotated"] as? Bool == true)
        let claude = try #require((h["agents"] as? [String: Any])?["claude"] as? [String: Any])
        #expect(claude["lastEventSeconds"] as? Int == 9)
        #expect(claude["lastNotUsedSeconds"] as? Int == 9)
        #expect(claude["lastNotUsedReason"] as? String == PulseHookReceiver.Ignored.notInstalled.rawValue)
        #expect(!text.contains("PreCompact"), "seconds and the receiver's reason, never an event's words")
    }

    @Test func statusIsAskedForAnywhereInArgv() throws {
        // A throwaway folder: no log, no snapshot — never the developer's own.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent(EventLog.fileName)
        let snapshot = dir.appendingPathComponent(BookSnapshot.fileName)
        #expect(StatusCLI.run(arguments: ["pulse-hook", "--hook", "claude"], logURL: log, snapshotURL: snapshot) == nil)
        let text = try #require(StatusCLI.run(arguments: ["pulse-hook", "--json", "--status"], logURL: log, snapshotURL: snapshot))
        let json = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(json["lamp"] as? String == "idle")
        let health = try #require(json["health"] as? [String: Any])
        #expect(health["snapshot"] as? Bool == false)
        #expect(health["logBytes"] as? Int == 0)
    }

    /// The case the turn-start clear is for: a new turn that has edited
    /// nothing yet is not editing what its last turn did.
    @Test func aNewTurnThatEditedNothingYetIsNoConflict() {
        var book = SessionBook()
        book.apply(prompt(.claude, "a", at: now - 400_000), nowMs: now)
        book.apply(edit(.claude, "a", "Sources/Auth.swift", at: now - 390_000), nowMs: now)
        book.apply(prompt(.claude, "a", at: now - 20_000, "Now the docs"), nowMs: now)
        book.apply(prompt(.codex, "b", at: now - 80_000), nowMs: now)
        book.apply(edit(.codex, "b", "Sources/Auth.swift", at: now - 10_000), nowMs: now)
        #expect(book.sessions[SessionKey(.claude, "a")]?.changedFiles.isEmpty == true)
        #expect(SessionConflicts.detect(in: book, nowMs: now).isEmpty,
                "Auth.swift was the last turn's: this one has touched nothing yet")
    }

    @Test func quietEndsAtItsDeadlineAndNeverOverflows() {
        let now: Int64 = 1_800_000_000_000
        #expect(StatusStore.quietEndDelayMs(until: now + 30 * 60_000, nowMs: now) == 30 * 60_000 + 250)
        #expect(StatusStore.quietEndDelayMs(until: now - 5_000, nowMs: now) == 250, "a deadline past is due now")
        #expect(StatusStore.quietEndDelayMs(until: .max, nowMs: now) == 86_400_000 + 250,
                "a hand-edited deadline centuries away sleeps a day and re-arms")
    }

    @Test func theGitWalkNeverBorrowsHomesRepository() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("pulse-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let notes = home.appendingPathComponent("notes/2026", isDirectory: true)
        try fm.createDirectory(at: home.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: notes, withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: home.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        let homePath = home.standardizedFileURL.path
        #expect(GitBranch.worktreeRoot(cwd: notes.path, home: homePath) == notes.path, "a dotfiles repo at ~ is not this folder's project")
        #expect(GitBranch.resolve(cwd: notes.path, home: homePath) == "")
        #expect(GitBranch.worktreeRoot(cwd: homePath, home: homePath) == homePath, "home itself still is")
        #expect(GitBranch.resolve(cwd: homePath, home: homePath) == "main")
    }
}
