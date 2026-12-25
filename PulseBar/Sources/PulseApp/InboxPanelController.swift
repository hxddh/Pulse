import AppKit
import PulseKit
import SwiftUI

/// Custom borderless floating NSPanel replacing the brittle NSPopover + ChangesWindowController split.
/// Smoothly resizes between Compact (420pt) and Split-View (880pt), supports Pin mode,
/// native macOS 15 vibrancy / macOS 26 Liquid Glass, and clean focus restoration.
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
        NSApp.activate(ignoringOtherApps: true)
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

    // MARK: - Panel Setup

    private func ensurePanel() -> KeyablePanel {
        if let panel { return panel }

        let view = InboxView(store: store)
        let hc = NSHostingController(rootView: view)
        self.hosting = hc

        let p = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.delegate = self
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true

        // Native translucent macOS container with crisp rounded corners.
        let visual = NSVisualEffectView()
        visual.material = .popover
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 0.5
        visual.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        hc.view.translatesAutoresizingMaskIntoConstraints = false
        visual.addSubview(hc.view)
        NSLayoutConstraint.activate([
            hc.view.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
            hc.view.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
            hc.view.topAnchor.constraint(equalTo: visual.topAnchor),
            hc.view.bottomAnchor.constraint(equalTo: visual.bottomAnchor),
        ])

        p.contentView = visual
        self.panel = p
        return p
    }

    private func positionPanel(_ panel: NSPanel, animated: Bool) {
        guard let hosting else { return }
        let targetSize = hosting.view.fittingSize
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
            _ = store.quietExpanded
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
