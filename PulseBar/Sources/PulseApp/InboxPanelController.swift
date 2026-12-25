import AppKit
import Observation
import PulseKit
import SwiftUI

/// Custom borderless floating NSPanel built natively on macOS 26 Liquid Glass (`NSGlassEffectView`).
/// Smoothly resizes between Compact (420pt) and Split-View (880pt), supports Pin mode,
/// native Space anchoring, and clean focus restoration.
@MainActor
package final class InboxPanelController: NSObject, NSWindowDelegate {
    private let store: AppStore
    private var panel: KeyablePanel?
    private var hosting: NSHostingController<InboxView>?
    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private var previousApp: NSRunningApplication?
    private var anchorButton: NSStatusBarButton?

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
        } else {
            open(anchoredTo: button, selectKey: nil, expand: nil)
        }
    }

    package func open(anchoredTo button: NSStatusBarButton?, selectKey: SessionKey?, expand: Bool?) {
        anchorButton = button ?? anchorButton
        if let selectKey {
            store.select(selectKey, expand: expand)
        } else if let expand {
            store.isExpanded = expand
        }

        let panel = ensurePanel()
        previousApp = NSWorkspace.shared.frontmostApplication
        if previousApp?.bundleIdentifier == Bundle.main.bundleIdentifier {
            previousApp = nil
        }

        positionPanel(panel, animated: false)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        store.panelOpen = true
        installMonitors()
        observeSizeChanges()
    }

    package func close(restorePreviousApp: Bool) {
        removeMonitors()
        panel?.orderOut(nil)
        store.panelOpen = false
        if restorePreviousApp, let prev = previousApp, !prev.isTerminated {
            prev.activate(options: [])
        }
        previousApp = nil
    }

    // MARK: - Panel Setup (Native macOS 26 Liquid Glass)

    private func ensurePanel() -> KeyablePanel {
        if let panel { return panel }

        let view = InboxView(store: store)
        let hc = NSHostingController(rootView: view)
        // Prevent SwiftUI intrinsic sizing from fighting NSPanel resize / glass edges.
        hc.sizingOptions = []
        self.hosting = hc

        let initialSize = hc.sizeThatFits(in: NSSize(width: 920, height: 640))
        let initialRect = NSRect(
            x: 0,
            y: 0,
            width: max(420, initialSize.width),
            height: max(210, initialSize.height)
        )

        // Assemble NSGlassEffectView + hosted SwiftUI content BEFORE attaching to NSPanel
        // to avoid implicit layout animation conflicts during first presentation.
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

    private func positionPanel(_ panel: NSPanel, animated: Bool) {
        guard let hosting else { return }
        let targetSize = hosting.sizeThatFits(in: NSSize(width: 920, height: 640))
        let width = max(420, targetSize.width)
        let height = max(210, targetSize.height)

        let screen = anchorButton?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var originX: CGFloat
        var originY: CGFloat

        if let button = anchorButton, let btnWin = button.window {
            let btnRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
            // Anchor right edge near status item (like macOS Control Center), clamped cleanly inside screen.
            originX = btnRect.maxX - width
            originY = btnRect.minY - height - 6
        } else {
            originX = visible.midX - width / 2
            originY = visible.maxY - height - 16
        }

        originX = max(visible.minX + 10, min(originX, visible.maxX - width - 10))
        originY = max(visible.minY + 10, min(originY, visible.maxY - height - 6))

        let frame = NSRect(x: originX, y: originY, width: width, height: height)
        panel.setFrame(frame, display: true, animate: animated)
    }

    private func observeSizeChanges() {
        withObservationTracking {
            _ = store.isExpanded
            _ = store.projection.items.count
            _ = store.projection.reviewedHistory.count
            _ = store.quietExpanded
            _ = store.reviewedExpanded
            _ = store.isFiltering
            _ = store.filterText
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                self.positionPanel(panel, animated: true)
                self.observeSizeChanges()
            }
        }
    }

    // MARK: - Keyboard & Outside-Click Monitors

    private func installMonitors() {
        removeMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            return self.store.handleKeyDown(event) ? nil : event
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
