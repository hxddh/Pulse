import AppKit
import Observation
import PulseKit
import SwiftUI

/// Fast 420pt borderless floating NSPanel built natively on macOS 26 Liquid Glass (`NSGlassEffectView`).
/// For a glance; reading a result and its changes happens in the resizable `WorkbenchWindowController`.
@MainActor
package final class InboxPanelController: NSObject, NSWindowDelegate {
    private let store: AppStore
    private var panel: KeyablePanel?
    private var hosting: NSHostingController<InboxView>?
    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var anchorButton: NSStatusBarButton?
    private var lastClosedAt: Date = .distantPast
    private var isObservingSize = false

    package var isVisible: Bool {
        panel?.isVisible ?? false
    }

    package init(store: AppStore) {
        self.store = store
        super.init()
    }

    package func toggle(anchoredTo button: NSStatusBarButton?) {
        if isVisible {
            close(restorePreviousApp: true)
            return
        }
        // Prevent immediate reopen when clicking the status-bar icon just dismissed the popover via windowDidResignKey.
        if Date().timeIntervalSince(lastClosedAt) < 0.18 {
            return
        }
        open(anchoredTo: button, selectKey: nil)
    }

    package func open(anchoredTo button: NSStatusBarButton?, selectKey: SessionKey?) {
        anchorButton = button ?? anchorButton
        store.popoverKey = selectKey
        // Only clear filter when the review window is not actively open, so glancing at the popover never wipes review search.
        if !isVisible && !store.workbenchOpen { store.clearFilter() }

        let panel = ensurePanel()
        previousApp = NSWorkspace.shared.frontmostApplication
        if previousApp?.bundleIdentifier == Bundle.main.bundleIdentifier {
            previousApp = nil
        }

        positionPanel(panel)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        store.panelOpen = true
        installMonitors()
        observeSizeChanges()
    }

    package func close(restorePreviousApp: Bool) {
        let wasVisible = isVisible
        removeMonitors()
        panel?.orderOut(nil)
        store.panelOpen = false
        if wasVisible {
            store.isFiltering = false
            if !store.workbenchOpen { store.clearFilter() }
            lastClosedAt = Date()
        }
        if restorePreviousApp, let prev = previousApp, !prev.isTerminated {
            NSApp.yieldActivation(to: prev)
            _ = prev.activate()
        }
        previousApp = nil
    }

    // MARK: - Panel Setup (Native macOS 26 Liquid Glass)

    private func ensurePanel() -> KeyablePanel {
        if let panel { return panel }

        let view = InboxView(store: store)
        let hc = NSHostingController(rootView: view)
        hc.sizingOptions = []
        self.hosting = hc

        let initialSize = hc.sizeThatFits(in: NSSize(width: 420, height: 560))
        let initialRect = NSRect(
            x: 0,
            y: 0,
            width: 420,
            height: max(220, min(560, initialSize.height))
        )

        let glass = NSGlassEffectView(frame: initialRect)
        glass.style = .regular
        glass.cornerRadius = 18
        hc.view.frame = glass.bounds
        hc.view.autoresizingMask = [.width, .height]
        glass.contentView = hc.view

        let p = KeyablePanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.delegate = self
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.contentView = glass

        self.panel = p
        return p
    }

    private func positionPanel(_ panel: NSPanel) {
        guard let hosting else { return }
        let targetSize = hosting.sizeThatFits(in: NSSize(width: 420, height: 560))
        let width: CGFloat = 420
        let height = max(220, min(560, targetSize.height))

        let screen = anchorButton?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var originX: CGFloat
        var originY: CGFloat

        if let button = anchorButton, let btnWin = button.window {
            let btnRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
            originX = btnRect.maxX - width
            originY = btnRect.minY - height - 6
        } else {
            originX = visible.midX - width / 2
            originY = visible.maxY - height - 16
        }

        originX = max(visible.minX + 10, min(originX, visible.maxX - width - 10))
        originY = max(visible.minY + 10, min(originY, visible.maxY - height - 6))

        let frame = NSRect(x: originX, y: originY, width: width, height: height)
        // Never use blocking `animate: true` here so filter typing & list updates stay 120fps smooth.
        panel.setFrame(frame, display: true, animate: false)
    }

    private func observeSizeChanges() {
        guard !isObservingSize else { return }
        isObservingSize = true
        withObservationTracking {
            _ = store.projection.items.count
            _ = store.historyTurns.count
            _ = store.connections
            _ = store.toastMessage
            _ = store.filterText
            _ = store.quietExpanded
            _ = store.reviewedExpanded
            _ = store.isFiltering
            _ = store.settings.dismissedSetup
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isObservingSize = false
                guard let panel = self.panel, panel.isVisible else { return }
                self.positionPanel(panel)
                self.observeSizeChanges()
            }
        }
    }

    // MARK: - Scoped Keyboard & Outside-Click Monitors

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible, event.window === panel else { return event }
            return self.store.handleKeyDown(event, inWorkbench: false) ? nil : event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, !self.store.isPinned else { return }
                self.close(restorePreviousApp: false)
            }
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    package func windowDidResignKey(_ notification: Notification) {
        if !store.isPinned && isVisible {
            close(restorePreviousApp: false)
        }
    }
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
