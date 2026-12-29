import AppKit
import PulseApp
import PulseKit

/// Presses real keys in the real windows, and looks at what the person would find afterwards.
///
/// `PulseQA --interact`, with a throwaway home in `CFFIXED_USER_HOME` (`scripts/qa_captures.sh`).
@MainActor
enum Interaction {
    private struct Failed: Error, CustomStringConvertible { let description: String }

    static func start() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                Darwin.exit(0)
            } catch {
                fputs("interaction failed: \(error)\n", stderr)
                Darwin.exit(1)
            }
        }
        app.run()
        Darwin.exit(1)
    }

    /// Arrow keys as a keyboard sends them: with flags of their own, and Caps Lock down for good measure.
    private static let arrow: NSEvent.ModifierFlags = [.function, .numericPad, .capsLock]

    private static func run() async throws {
        let work = try Capture.throwawayHome()
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appendingPathComponent("pulse"), repo = work.appendingPathComponent("shop")
        try Capture.seed(data: data, repo: repo)
        let store = AppStore(directory: data)
        let popover = InboxPanelController(store: store)
        let review = WorkbenchWindowController(store: store)
        store.onClosePanel = { popover.close(restorePreviousApp: $0) }
        store.onOpenWorkbench = { review.open(selectKey: $0, tab: $1) }
        store.onCloseWorkbench = { review.close() }
        store.isWorkbenchOnScreen = { review.isOnScreen }
        store.start()
        try await Capture.wait("four sessions") { store.projection.items.count == 4 }
        let keys = store.visibleItems.map(\.record.key)

        // The popover: arrows, search, Esc, Space.
        popover.open(anchoredTo: nil, selectKey: nil)
        try await Task.sleep(for: .milliseconds(500))
        let reviewSelection = store.selectedKey
        try await press(125, arrow)
        try check(store.popoverItem?.record.key == keys[1], "↓ in the popover selects the second session")
        try check(store.selectedKey == reviewSelection, "the popover leaves the review window's page alone")
        try await press(126, arrow)
        try check(store.popoverItem?.record.key == keys[0], "↑ goes back to the first")
        try await press(44, [], "/")
        try check(editing(), "/ puts the cursor in the popover's search")
        for (code, letter) in [(1, "s"), (4, "h"), (31, "o"), (35, "p")] { try await press(UInt16(code), [], letter) }
        try check(store.filterText == "shop" && store.visibleItems.count == 1, "typing searches (\(store.filterText), \(store.visibleItems.count))")
        try await press(53)
        try check(store.filterText.isEmpty && popover.isVisible, "Esc first clears the search")
        try await press(53)
        try check(!popover.isVisible, "Esc then closes the popover")
        popover.open(anchoredTo: nil, selectKey: keys[1])
        try await Task.sleep(for: .milliseconds(300))
        try await press(49, [], " ")
        try check(review.isVisible && store.selectedKey == keys[1], "Space opens the session for review")

        // The review window: arrows, marking seen, history, search.
        try await Task.sleep(for: .milliseconds(500))
        try await press(126, arrow)
        try check(store.selectedKey == keys[0], "↑ in the review window")
        guard let result = keys.first(where: { $0.identifier == "result" }), let failed = keys.first(where: { $0.identifier == "failed" })
        else { throw Failed(description: "no result to review") }
        store.select(failed)
        store.dismissOrMarkSeen(result)
        try check(store.selectedKey == failed, "marking one session seen leaves the page on another")
        try await press(2, .command, "d")
        try check(store.projection.readyCount == 0 && store.selectedKey != failed, "⌘D marks the page seen and moves on")
        try await Capture.wait("both results in history") { store.historyTurns.count == 2 }
        for _ in 0..<6 where store.selectedReviewed == nil { try await press(125, arrow) }
        try check(store.selectedReviewed != nil, "↓ goes on into history")
        try await press(6, .command, "z")
        try check(store.projection.readyCount == 1, "⌘Z takes the last one back")
        try await press(44, [], "/")
        try check(editing(), "/ puts the cursor in the review window's search")
        store.filterText = "Postgres"
        try await press(53)
        try check(store.filterText.isEmpty && review.isVisible, "Esc clears the search and leaves the window open")

        // Only what is in front of the person counts as shown to them.
        if NSApp.isActive {
            try check(store.resultsOnScreen, "the window in front shows results")
        } else {
            print("note: this session cannot bring an app to the front; only the window behind is checked")
        }
        NSApp.hide(nil)
        try await Task.sleep(for: .milliseconds(500))
        try check(!store.resultsOnScreen, "a hidden window shows nobody anything")
        NSApp.unhide(nil)
        try await Task.sleep(for: .milliseconds(500))
        try await press(13, .command, "w")
        try check(!review.isVisible, "⌘W closes the review window")
        store.stop()
    }

    private static func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = "") async throws {
        guard let window = NSApp.windows.first(where: { $0.isKeyWindow }) ?? NSApp.windows.last(where: { $0.isVisible && $0.canBecomeKey }),
              let event = NSEvent.keyEvent(
                  with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: window.windowNumber, context: nil, characters: characters,
                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
              )
        else { throw Failed(description: "no window for key \(code)") }
        NSApp.postEvent(event, atStart: false)
        try await Task.sleep(for: .milliseconds(200))
    }

    private static func editing() -> Bool {
        NSApp.windows.contains { $0.isVisible && ($0.firstResponder as? NSTextView)?.isEditable == true }
    }

    private static func check(_ holds: Bool, _ what: String) throws {
        guard holds else { throw Failed(description: what) }
        print("ok: \(what)")
    }
}
