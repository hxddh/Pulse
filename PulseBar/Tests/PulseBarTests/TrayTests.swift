import Foundation
import AppKit
import Testing
import XCTest
@testable import PulseApp
@testable import PulseQA
@testable import PulseKit

// Tray: keyboard interaction, row models, list order, landing plan, lamp, and copy.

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

/// The tray's keyboard: move, go, mark as handled, close.
@Suite("Tray interaction")
struct TrayInteractionTests {
    private let rows = [
        TrayKeys.Row(key: "wait", dismissable: true, canFocus: true),
        TrayKeys.Row(key: "result", dismissable: true, canFocus: true),
        TrayKeys.Row(key: "running", canFocus: true),
        TrayKeys.Row(key: "process"),
    ]

    private func press(_ state: TrayKeys.State, _ keys: [TrayKeys.Key], rows: [TrayKeys.Row]? = nil) -> TrayKeys.Outcome {
        let on = rows ?? self.rows
        var outcome = TrayKeys.Outcome(state: state, effect: nil, handled: true)
        for key in keys {
            outcome = TrayKeys.reduce(outcome.state, key, rows: on)
        }
        return outcome
    }

    @Test func arrowsMoveTheSelectionAndStopAtTheEnds() {
        let down = press(TrayKeys.State(), [.down])
        #expect(down.state.selected == "wait")
        let end = press(down.state, [.down, .down, .down, .down, .down])
        #expect(end.state.selected == "process")
        let up = press(end.state, [.up])
        #expect(up.state.selected == "running")
        let fromNothingUp = press(TrayKeys.State(), [.up])
        #expect(fromNothingUp.state.selected == "process")
    }

    @Test func returnOnlyEverGoesToTheTerminal() {
        for key: SessionKey in ["wait", "result", "running"] {
            #expect(press(TrayKeys.State(selected: key), [.enter]).effect == .focus(key))
        }
        #expect(press(TrayKeys.State(selected: "process"), [.enter]).effect == nil, "nowhere to go")
    }

    @Test func dismissHandlesAWaitOrAResultOnly() {
        #expect(press(TrayKeys.State(selected: "wait"), [.dismiss]).effect == .dismiss("wait"))
        #expect(press(TrayKeys.State(selected: "result"), [.dismiss]).effect == .dismiss("result"))
        #expect(press(TrayKeys.State(selected: "running"), [.dismiss]).effect == nil)
    }

    /// A background session has no terminal: ↩ copies the way in. The space
    /// bar unfolds only a card with more to show.
    @Test func aBackgroundRowIsAttachedAndSpaceUnfolds() {
        let rows = [TrayKeys.Row(key: "background", dismissable: true, canAttach: true, canExpand: true)]
        #expect(press(TrayKeys.State(selected: "background"), [.enter], rows: rows).effect == .copyAttach("background"))
        #expect(press(TrayKeys.State(selected: "background"), [.words], rows: rows).effect == .toggleWords("background"))
        let nothing = press(TrayKeys.State(selected: "running"), [.words])
        #expect(nothing.effect == nil && nothing.handled)
        #expect(TrayKeys.key(keyCode: 49, characters: " ", command: false) == .words)
    }

    @Test func escapeClosesAndShortcutsMapCleanly() {
        let esc = press(TrayKeys.State(selected: "wait"), [.escape])
        #expect(esc.effect == .closeTray)
        #expect(TrayKeys.key(keyCode: 36, characters: "\r", command: false) == .enter)
        #expect(TrayKeys.key(keyCode: 51, characters: "\u{7F}", command: false) == nil, "a bare Delete answers nothing")
        #expect(TrayKeys.key(keyCode: 51, characters: "\u{7F}", command: true) == .dismiss)
        #expect(TrayKeys.key(keyCode: 2, characters: "d", command: true) == .dismiss)
        #expect(TrayKeys.key(keyCode: 53, characters: "\u{1B}", command: false) == .escape)
        #expect(TrayKeys.key(keyCode: 125, characters: "", command: false) == .down)
        #expect(TrayKeys.key(keyCode: 126, characters: "", command: false) == .up)
    }
}

final class TrayGlanceResetTests: XCTestCase {
    @MainActor
    func testEachOpenGivesTheTrayANewIdentity() {
        let store = StatusStore()
        let ui = TrayUI(store: store)
        let atLaunch = ui.generation
        ui.open(pointer: .zero)
        let firstOpen = ui.generation
        ui.open(pointer: .zero)
        let secondOpen = ui.generation
        XCTAssertNotEqual(atLaunch, firstOpen)
        XCTAssertNotEqual(firstOpen, secondOpen, "every open discards the previous view state")
        _ = TrayView(store: store, ui: ui)
    }
}

final class StatusLampTests: XCTestCase {
    func testStatusBarLampsKeepTheirStateColors() {
        for lamp in Lamp.allCases {
            XCTAssertEqual(lamp.statusBarImage.isTemplate, lamp.isGrey, "\(lamp): only grey follows the menu bar")
        }
        XCTAssertTrue(Lamp.processOnly.isGrey)
        XCTAssertFalse(Lamp.done.isGrey)
        XCTAssertEqual(Lamp.done.nsColor, Lamp.failed.nsColor, "both are results")
        XCTAssertNotEqual(Lamp.done.statusBarImage.tiffRepresentation, Lamp.failed.statusBarImage.tiffRepresentation, "the mark says which")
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
                for glance in [Lamp.idle, .running, .stalled, .waiting, .done] {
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
            XCTAssertEqual(visible.count, 5)
            for (glance, pixels) in visible {
                XCTAssertGreaterThan(pixels, 8, "\(glance) disappeared in \(appearanceName.rawValue)")
            }
            XCTAssertEqual(rgba.count, 5, "red, blue, green, grey and orange merged in \(appearanceName.rawValue)")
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

    /// A tty, a pane and a window number go to another terminal after the
    /// process or its server is gone (a Mac that restarted): a kept result
    /// never lands on one. A UUID still names its own.
    @Test(arguments: [
        ("tmux:%0;tmuxsock:/private/tmp/tmux-501/default;iterm:w0t1p0:ABCD;tty:/dev/ttys004;term:tmux;app:com.googlecode.iterm2", [LandingStep.activateApp(bundleIDs: ["com.googlecode.iterm2"])]),
        ("zellij:0;zellijsession:main;iterm:w0t1p0:ABCD;term:iTerm.app", [.activateApp(bundleIDs: ["com.googlecode.iterm2"])]),
        ("wezterm:0;weztermsock:/tmp/gui-sock-9;term:WezTerm", [.activateApp(bundleIDs: ["com.github.wez.wezterm"])]),
        ("kitty:1;kittysock:unix:/tmp/kitty-501;app:net.kovidgoyal.kitty", [.activateApp(bundleIDs: ["net.kovidgoyal.kitty"])]),
        ("tty:/dev/ttys004;term:Apple_Terminal", [.activateApp(bundleIDs: ["com.apple.Terminal"])]),
        ("iterm:w0t1p0:ABCD;tty:/dev/ttys004;term:iTerm.app", [.iTermSession(uniqueID: "ABCD"), .activateApp(bundleIDs: ["com.googlecode.iterm2"])]),
    ])
    func afterItsProcessOnlyAUniqueNameIsAPlace(raw: String, steps: [LandingStep]) {
        #expect(LandingPlan.make(handle: LandingHandle(raw).afterExit(), cwd: "/w/app").steps == steps)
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
        #expect(vscode.precision == .window)
        let cursor = LandingPlan.make(
            handle: LandingHandle("term:vscode;app:com.todesktop.230313mzl4w4u92"), cwd: "/Users/me/app"
        )
        #expect(cursor.steps.first == LandingStep.openFolder(bundleIDs: HostAppKind.cursor.bundleIDs, path: "/Users/me/app"))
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

    @Test func theScriptedStepsAreAlwaysPlanned() {
        let iterm = LandingPlan.make(handle: LandingHandle("iterm:w0t1p0:ABCD;tty:/dev/ttys007;term:iTerm.app"), cwd: "")
        #expect(iterm.steps.first == .iTermSession(uniqueID: "ABCD"))
        #expect(iterm.precision == .exact)
        let terminal = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys001"), cwd: "")
        #expect(terminal.steps == [.ttyTab(tty: "ttys001")])
        for placeholder in ["tty:?", "tty:??", "tty:-"] {
            #expect(LandingPlan.make(handle: LandingHandle(placeholder), cwd: "").isEmpty, "\(placeholder)")
        }
    }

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
        ])
        #expect(plan.precision == .exact)
        let relative = LandingPlan.make(handle: LandingHandle("wezterm:3;weztermsock:gui-sock;term:WezTerm"), cwd: "")
        #expect(relative.steps.first == .weztermPane(pane: "3", socket: ""))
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
        #expect(bare?.environment(over: base) == ["HOME": "/Users/me"])
        #expect(LandingPlan.weztermCommand(bundlePath: bundle, pane: "3 --x", socket: "") == nil)
        #expect(LandingPlan.weztermCommand(bundlePath: "WezTerm.app", pane: "3", socket: "") == nil)
    }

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
        #expect(noRemote.steps == [.activateApp(bundleIDs: [LandingPlan.kittyBundleID])])
        #expect(noRemote.precision == .app)
        for listen in ["tcp:localhost:12488", "unix:@kitty", "fd:3", "unix:relative"] {
            let steps = LandingPlan.make(handle: LandingHandle("kitty:5;kittysock:\(listen)"), cwd: "").steps
            #expect(steps == [.activateApp(bundleIDs: [LandingPlan.kittyBundleID])], "\(listen)")
        }
        #expect(LandingPlan.make(handle: LandingHandle("kitty:5;kittysock:unix:/tmp/k;term:ghostty"), cwd: "").steps
            == [.activateApp(bundleIDs: ["com.mitchellh.ghostty"])])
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
        #expect(LandingPlan.make(handle: LandingHandle("zellij:2;zellijsession:s;tty:/dev/ttys009"), cwd: "").isEmpty)
        for bad in ["zellij:2;zellijsession:--help;term:iTerm.app", "zellij:2;zellijsession:a b;term:iTerm.app", "zellij:x;zellijsession:s;term:iTerm.app"] {
            let steps = LandingPlan.make(handle: LandingHandle(bad), cwd: "").steps
            let tried = steps.contains { if case .zellijPane = $0 { return true } else { return false } }
            #expect(!tried, "\(bad)")
        }
    }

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

    @Test func aDetachedSessionLandsOnItsHostOrNowhere() {
        let codex = LandingPlan.make(handle: LandingHandle("detached:1;app:com.openai.codex;host:codexApp"), cwd: "/Users/me/app")
        #expect(codex.steps == [.activateApp(bundleIDs: HostAppKind.codexApp.bundleIDs)])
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

        let daemon = LandingHandle("detached:1;tmux:%2;iterm:w0t1p0:AB;tty:/dev/ttys004;term:iTerm.app;app:com.googlecode.iterm2")
        #expect(daemon.detached)
        #expect(LandingPlan.make(handle: daemon, cwd: "/Users/me/app", pid: 4312).isEmpty)
        #expect(LandingPlan.make(handle: LandingHandle("detached:1"), cwd: "/Users/me/app").isEmpty)
        #expect(LandingPlan.make(handle: LandingHandle("detached:1;host:other"), cwd: "", pid: 812).steps == [.activateOwner(pid: 812)])
        #expect(LandingPlan.make(handle: LandingHandle("detached:1;host:other"), cwd: "").isEmpty)
        #expect(LandingPlan.make(handle: LandingHandle("detached:1"), cwd: "", hostApp: .cursor).steps
            == [.activateApp(bundleIDs: HostAppKind.cursor.bundleIDs)])
    }

    @Test func anAgentAppIsNeverAnEditor() {
        #expect(LandingPlan.editor(handle: LandingHandle(), hostApp: .codexApp) == nil)
        #expect(LandingPlan.editor(handle: LandingHandle("host:claudeApp"), hostApp: nil) == nil)
        #expect(LandingPlan.editor(handle: LandingHandle("host:vsCode"), hostApp: nil) == .vsCode)
        let tab = LandingPlan.make(handle: LandingHandle("tty:/dev/ttys001;host:codexApp"), cwd: "/Users/me/app", hostApp: .codexApp)
        #expect(tab.steps == [.ttyTab(tty: "ttys001")])
    }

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

    @Test func precisionFollowsThePlan() {
        var row = AgentRow(key: "claude|s1")
        #expect(!row.canFocusTerminal)
        row.landingPlan = LandingPlan.make(handle: LandingHandle("term:ghostty"), cwd: "")
        #expect(row.landingPlan.precision == .app)
        row.landingPlan = LandingPlan.make(handle: LandingHandle("term:vscode"), cwd: "/Users/me/app")
        #expect(row.landingPlan.precision == .window)
        row.landingPlan = LandingPlan.make(handle: LandingHandle("tmux:%1"), cwd: "")
        #expect(row.landingPlan.precision == .exact)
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

    func testSpellingAndChineseSpacing() {
        for key in L10n.Key.allCases {
            XCTAssertFalse(L10n.t(key, .en).contains("Grey"), "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).contains("上一步 %@"), "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).contains("已经 %@"), "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).contains("%@ 没有"), "\(key)")
            XCTAssertFalse(L10n.t(key, .en).localizedCaseInsensitiveContains("activity feed"), "\(key)")
        }
        XCTAssertTrue(L10n.t(.lampRuleIdle, .en).hasPrefix("Gray:"))
    }
}

final class LocalizedCopyTests: XCTestCase {
    func testWaitKindTranslationIsSharedWithTheBuilder() {
        XCTAssertEqual(L10n.waitKind(.permission, .zh), L10n.t(.kindPermission, .zh))
        XCTAssertEqual(L10n.waitKind(.question, .zh), L10n.t(.kindInput, .zh))
        XCTAssertEqual(L10n.waitKind(.waiting, .zh), L10n.t(.kindWaiting, .zh))
    }
}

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
        XCTAssertTrue(L10n.duration(600, .zh).contains("分"))
        XCTAssertTrue(L10n.duration(7200, .zh).contains("小时"))
    }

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

    func testNoCopyUsesAPluralHack() {
        for key in L10n.Key.allCases {
            XCTAssertFalse(L10n.t(key, .en).contains("(s)"), "\(key): a plural hack")
        }
    }
}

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

@MainActor
@Suite("Terminal tab script", .serialized)
struct TerminalTabScriptTests {
    @Test(arguments: [TerminalFocus.terminalTabScript(tty: "ttys003"), TerminalFocus.iTermTabScript(tty: "ttys003")])
    func aTabSearchActivatesOnlyOnAMatch(script: String) throws {
        let match = try #require(script.range(of: "if ttyName is \"/dev/ttys003\" or ttyName is \"ttys003\""))
        let activate = try #require(script.range(of: "activate"))
        #expect(activate.lowerBound > match.upperBound)
    }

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

    @MainActor
    func testAnActionNoticeIsAttachedToItsOwnRow() {
        let s = store()
        let row = liveRow()
        XCTAssertNil(s.rowActionNotices[row.key])
        s.noteRowAction(row.key, RowNotice(text: s.tr(.focusFailed)))
        XCTAssertEqual(s.rowActionNotices[row.key]?.text, s.tr(.focusFailed))

        var other = liveRow()
        other.key = "codex|s2"
        XCTAssertNil(s.rowActionNotices[other.key])
    }

    @MainActor
    func testEveryFailureSentenceIsRealCopyInBothLanguages() {
        for key in [L10n.Key.focusFailed, .focusAppOnly, .focusAppOnlyAutomation] {
            XCTAssertFalse(L10n.t(key, .en).isEmpty, "\(key)")
            XCTAssertFalse(L10n.t(key, .zh).isEmpty, "\(key)")
            XCTAssertNotEqual(L10n.t(key, .en), L10n.t(key, .zh), "\(key)")
        }
    }
}

@Suite("Row model and surfaces")
struct RowModelTests {
    let now: Int64 = 1_800_000_000_000

    private func row(_ status: AgentRow.Status, task: String = "", key: SessionKey = "claude|s1") -> AgentRow {
        var row = AgentRow(key: key, status: status)
        row.cwd = "/Users/me/code/Pulse"
        row.branch = "feat"
        row.task = task
        return row
    }

    @Test func theTitleIsTheJobAndTheStateIsNeverIt() {
        let named = TrayRowModel.make(.init(row: row(.running(stalled: false), task: "Fix the parser"), showBranch: true, lang: .en, nowMs: now))
        #expect(named.title == "Fix the parser")
        #expect(named.place == "Claude · Pulse · feat")
        #expect(named.detail == "Pulse · feat")
        let bare = TrayRowModel.make(.init(row: row(.running(stalled: false)), lang: .en, nowMs: now))
        #expect(bare.title == "Pulse")
        #expect(bare.place == "Claude")
        #expect(bare.detail == "", "the project is the title: never said twice")
    }

    /// A wait is always a card and shows its ask whole; a result is one only
    /// when it is the first.
    @Test func aCardIsAWaitOrTheFirstResult() {
        let ask = "Bash: " + String(repeating: "npm run build && ", count: 40) + "npm publish"
        let wait = TrayRowModel.make(.init(row: row(.needsYou(Block(kind: .permission, ask: ask, sinceMs: now - 60_000))), lang: .en, nowMs: now))
        #expect(wait.isCard && wait.isUnread)
        #expect(wait.summary == .ask(ask))
        #expect(wait.askIsCode)
        let question = TrayRowModel.make(.init(row: row(.needsYou(Block(kind: .question, ask: "Which one?"))), lang: .en, nowMs: now))
        #expect(!question.askIsCode, "a question is prose")
        let result = row(.yourTurn(sinceMs: now - 60_000))
        #expect(TrayRowModel.make(.init(row: result, expanded: true, lang: .en, nowMs: now)).isCard)
        let line = TrayRowModel.make(.init(row: result, lang: .en, nowMs: now))
        #expect(!line.isCard && line.isUnread)
        let running = TrayRowModel.make(.init(row: row(.running(stalled: false)), expanded: true, lang: .en, nowMs: now))
        #expect(!running.isCard && !running.isUnread)
    }

    @Test func aResultSaysWhatItsTurnDid() {
        let facts = SessionFacts(
            lastWords: "Done.", turnStartMs: now - 13 * 60_000, turnDenied: 2,
            turnFiles: ["/a", "/b", "/c"], background: true
        )
        let face = TrayRowModel.make(.init(row: row(.yourTurn(sinceMs: now - 60_000)), facts: facts, expanded: true, lang: .zh, nowMs: now))
        #expect(face.summary == .words("Done."))
        #expect(face.facts == "用时 12分钟 · 改了 3 个文件 · 被拦下 2 次 · 还有后台任务")
        let quiet = TrayRowModel.make(.init(row: row(.yourTurn(sinceMs: now - 60_000)), expanded: true, lang: .zh, nowMs: now))
        #expect(quiet.facts == nil, "nothing known, nothing said")
        let failed = TrayRowModel.make(.init(
            row: row(.yourTurn(sinceMs: now - 60_000, failed: true)), facts: SessionFacts(lastError: "overloaded"), lang: .en, nowMs: now
        ))
        #expect(failed.lamp == .failed)
        #expect(failed.summary == .error("Turn failed: overloaded"))
    }

    /// A long outcome folds to its start and its end; asked for, all of it
    /// shows. A short one has nothing to unfold.
    @Test func aCardFoldsLongWordsAndOpensThem() {
        let words = "## Summary\n**Fixed** the `login` loop.\n\n" + (1...12).map { "- change \($0)" }.joined(separator: "\n") + "\n\nTwo tests still fail. Shall I look?"
        let facts = SessionFacts(lastWords: words)
        let result = row(.yourTurn(sinceMs: now - 60_000))
        let closed = TrayRowModel.make(.init(row: result, facts: facts, expanded: true, lang: .en, nowMs: now))
        #expect(closed.wordsOpen == false)
        #expect(closed.summary?.text.hasSuffix("Two tests still fail. Shall I look?") == true, "what it ended on is never folded away")
        #expect(closed.summary?.text.contains("change 12") == false)
        let open = TrayRowModel.make(.init(row: result, facts: facts, expanded: true, wordsOpen: true, lang: .en, nowMs: now))
        #expect(open.wordsOpen == true)
        #expect(open.summary?.text.contains("• change 12") == true)
        let line = TrayRowModel.make(.init(row: result, facts: facts, wordsOpen: true, lang: .en, nowMs: now))
        #expect(line.wordsOpen == nil)
        #expect(line.summary == .words("Fixed the login loop."), "a line says what it did, not a heading")
        let short = TrayRowModel.make(.init(row: result, facts: SessionFacts(lastWords: "Done."), expanded: true, lang: .en, nowMs: now))
        #expect(short.wordsOpen == nil)
    }

    @Test func aBackgroundRowSaysSoAndOffersItsCommand() {
        var background = row(.yourTurn(sinceMs: now - 60_000), task: "Fix the parser")
        background.attachCommand = "claude attach 7f3a21bc"
        let face = TrayRowModel.make(.init(row: background, expanded: true, lang: .zh, nowMs: now))
        #expect(face.place == "Claude · Pulse · 后台")
        #expect(face.attachCommand == "claude attach 7f3a21bc")
        #expect(!face.canFocus)
    }

    @Test func aRunningRowShowsItsPlan() {
        let facts = SessionFacts(turnStartMs: now - 60_000, plan: SessionBook.PlanProgress(done: 3, total: 7, now: "Write tests", ms: now - 1_000))
        let face = TrayRowModel.make(.init(row: row(.running(stalled: false)), facts: facts, lang: .zh, nowMs: now))
        #expect(face.summary == .words("第 4 项，共 7 项 · Write tests"))
        #expect(face.progress == TrayRowModel.Progress(done: 3, total: 7))
    }

    @Test func theHeaderSaysWhatMattersFirst() {
        func header(_ rows: [AgentRow], _ lang: ResolvedLanguage = .en) -> [String] {
            let model = TrayHeaderModel.make(counts: TrayState.Counts(rows: rows), lang: lang)
            return [model.title, model.detail]
        }
        let wait = row(.needsYou(Block(kind: .question)), key: "claude|w")
        let result = row(.yourTurn(sinceMs: now), key: "claude|r")
        let running = row(.running(stalled: false), key: "codex|b")
        #expect(header([wait, result, running]) == ["1 needs you", "1 new result · 1 running"])
        #expect(header([result, result, running], .zh) == ["2 个新结果", "1 个在跑"])
        #expect(header([running]) == ["No new results", "1 running"])
        #expect(header([row(.recent(.atPrompt))]) == ["No new results", ""])
        #expect(header([]) == ["Pulse", ""])
    }

    /// The quiet rows fold; a row that mattered since the tray opened stays
    /// where it was, and one that woke up joins the list.
    @Test func theQuietRowsFoldAndNothingMovesUnderThePointer() {
        let a = row(.yourTurn(sinceMs: now), key: "claude|a")
        let b = row(.running(stalled: false), key: "claude|b")
        let c = row(.recent(.atPrompt), key: "claude|c")
        let frozen: [SessionKey] = ["claude|a", "claude|b", "claude|c"]
        let kept: Set<SessionKey> = ["claude|a", "claude|b"]
        let open = TrayOrder.split([a, b, c], kept: kept, frozen: frozen)
        #expect(open.shown.map(\.key) == ["claude|a", "claude|b"])
        #expect(open.quiet.map(\.key) == ["claude|c"])
        var seen = a
        seen.status = .recent(.atPrompt)
        var woke = c
        woke.status = .running(stalled: false)
        let later = TrayOrder.split([b, woke, seen], kept: kept, frozen: frozen)
        #expect(later.shown.map(\.key) == frozen)
        #expect(later.quiet.isEmpty)
    }

    @Test func multiBranchProjectsOnlyDisambiguateWhenMultipleBranchesExist() {
        var r1 = AgentRow(key: "claude|1", status: .running(stalled: false))
        r1.cwd = "/Users/me/code/Pulse"
        r1.branch = "main"
        var r2 = AgentRow(key: "codex|2", status: .running(stalled: false))
        r2.cwd = "/Users/me/code/Pulse"
        r2.branch = "feat/v41"
        var r3 = AgentRow(key: "pi|3", status: .running(stalled: false))
        r3.cwd = "/Users/me/code/Other"
        r3.branch = "main"
        #expect(TrayRowModel.multiBranchProjects(in: [r1, r2, r3]) == ["Pulse"])
    }

    @Test func surfaceFixturesCoverEveryDeclaredNameInBothLanguages() {
        for lang in [ResolvedLanguage.en, .zh] {
            let fixtures = SurfaceFixtures.all(lang: lang)
            #expect(fixtures.map(\.name) == SurfaceFixtures.names)
        }
    }
}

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
        #expect(rose == "Copilot needs you: Edit: src/main.swift")
        let held = WaitAnnouncement.text(previousBlocked: 2, rows: [old, new], lang: .en)
        #expect(held == nil)
        let fell = WaitAnnouncement.text(previousBlocked: 2, rows: [old], lang: .en)
        #expect(fell == nil)
        let running = AgentRow(key: "codex|c", status: .running(stalled: false))
        let other = WaitAnnouncement.text(previousBlocked: 0, rows: [running], lang: .en)
        #expect(other == nil)
        let first = WaitAnnouncement.text(previousBlocked: nil, rows: [old], lang: .en)
        #expect(first == nil)
    }

    @Test func aWaitWithoutWordsSaysWhoAndInChinese() {
        let quiet = AgentRow(key: "pi|a", status: .needsYou(Block(kind: .waiting, sinceMs: now)))
        let text = WaitAnnouncement.text(previousBlocked: 0, rows: [quiet], lang: .en)
        #expect(text == "Pi needs you")
        let zh = WaitAnnouncement.text(previousBlocked: 0, rows: [waiting("claude|a", ask: "Bash: ls", since: now)], lang: .zh)
        #expect(zh == "Claude 需要你：Bash: ls")
    }

    @Test func aRowsTimeAndSpokenLabelAreClear() {
        var row = waiting("claude|a", ask: "Bash: npm test", since: now - 4 * 60_000)
        row.task = "Fix the flaky test"
        let face = TrayRowModel.make(TrayRowModel.Input(row: row, lang: .en, nowMs: now))
        #expect(face.ageText == "4m")
        #expect(face.accessibilityLabel.contains("Claude"))
        #expect(face.accessibilityLabel.contains("Fix the flaky test"))
    }
}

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
        #expect(keys["w|\(command)"] == #selector(NSWindow.performClose(_:)))
        #expect(keys["c|\(command)"] == #selector(NSText.copy(_:)))
        #expect(keys["a|\(command)"] == #selector(NSText.selectAll(_:)))
        #expect(keys["v|\(command)"] == #selector(NSText.paste(_:)))
        #expect(keys["q|\(command)"] == #selector(MainMenuActions.quit(_:)))
        #expect(keys[",|\(command)"] == #selector(MainMenuActions.settings(_:)))
        let zh = MainMenu.make(lang: .zh).items.map { $0.title }
        #expect(zh.contains(L10n.t(.menuEdit, .zh)))
    }
}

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

@Suite("Calibrate")
struct CalibrateTrayTests {
    let now: Int64 = 1_800_000_000_000

    @Test func piHeadlessGhostSuppressionTtyOwnershipHiddenRowsAndQuietTooltip() throws {
        var book = SessionBook()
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
        #expect(state.rows.map(\.key) == [SessionKey(.pi, "pi-live"), SessionKey.process(.pi, pid: 5003)], "an ended session is not listed")
        #expect(state.rows.first(where: { $0.isProcessOnly })?.branch == "feat/ui")
        #expect(state.snapshot.tooltip.contains("Quiet · 25m"))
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
        #expect(health.agents[.claude]?.lastEventMs == now - 9_000)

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
        #expect(!text.contains("PreCompact"))
    }

    @Test func statusIsAskedForAnywhereInArgv() throws {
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

    @Test func quietEndsAtItsDeadlineAndNeverOverflows() {
        let now: Int64 = 1_800_000_000_000
        #expect(StatusStore.quietEndDelayMs(until: now + 30 * 60_000, nowMs: now) == 30 * 60_000 + 250)
        #expect(StatusStore.quietEndDelayMs(until: now - 5_000, nowMs: now) == 250)
        #expect(StatusStore.quietEndDelayMs(until: .max, nowMs: now) == 86_400_000 + 250)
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
        #expect(GitBranch.worktreeRoot(cwd: notes.path, home: homePath) == notes.path)
        #expect(GitBranch.resolve(cwd: notes.path, home: homePath) == "")
        #expect(GitBranch.worktreeRoot(cwd: homePath, home: homePath) == homePath)
        #expect(GitBranch.resolve(cwd: homePath, home: homePath) == "main")
    }
}

