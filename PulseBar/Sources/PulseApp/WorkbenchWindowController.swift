import AppKit
import Observation
import PulseKit
import SwiftUI

/// Independent, resizable, movable native macOS 26 review window.
/// Remembers its frame (`PulseWorkbenchWindow`), supports optional `.floating` pin without blocking Spotlight,
/// and scopes keyboard shortcuts cleanly to itself.
@MainActor
package final class WorkbenchWindowController: NSObject, NSWindowDelegate {
    private let store: AppStore
    private var window: NSWindow?
    private var localKeyMonitor: Any?
    private var isObservingPin = false

    package var isVisible: Bool {
        window?.isVisible ?? false
    }

    package var isOnScreen: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    /// Its title is the project on the page, so this names it.
    package static let identifier = NSUserInterfaceItemIdentifier("PulseReview")

    package init(store: AppStore) {
        self.store = store
        super.init()
    }

    package func open(selectKey: SessionKey?, tab: DetailTab?) {
        if let selectKey {
            store.select(selectKey, tab: tab)
        } else if let tab {
            store.setActiveTab(tab)
        }

        let win = ensureWindow()
        win.level = store.workbenchPinned ? .floating : .normal
        NSApp.activate()
        if win.isMiniaturized { win.deminiaturize(nil) }
        win.makeKeyAndOrderFront(nil)
        store.workbenchOpen = true
        installMonitors()
        observePinState()
    }

    package func close() {
        window?.close()
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }

        let view = WorkbenchView(store: store)
        let hosting = NSHostingController(rootView: view)
        // The window is as large as the person made it, not as the page in it would like.
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = .all

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Pulse"
        win.identifier = Self.identifier
        win.toolbarStyle = .unified
        win.isMovableByWindowBackground = false
        win.contentViewController = hosting
        // Taking in its content changes it.
        win.setContentSize(NSSize(width: 1120, height: 720))
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.setFrameAutosaveName("PulseWorkbenchWindow")
        if !win.setFrameUsingName("PulseWorkbenchWindow") {
            win.center()
        }

        self.window = win
        return win
    }

    private func observePinState() {
        guard !isObservingPin else { return }
        isObservingPin = true
        withObservationTracking {
            _ = store.workbenchPinned
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isObservingPin = false
                guard let win = self.window, win.isVisible else { return }
                win.level = self.store.workbenchPinned ? .floating : .normal
                self.observePinState()
            }
        }
    }

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let win = self.window, win.isVisible, event.window === win else { return event }
            return self.store.handleKeyDown(event, inWorkbench: true) ? nil : event
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    /// SwiftUI clears a window's `minSize`, so the smallest size is kept here.
    package func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: max(880, frameSize.width), height: max(580, frameSize.height))
    }

    package func windowWillClose(_ notification: Notification) {
        removeMonitors()
        store.workbenchOpen = false
    }
}
