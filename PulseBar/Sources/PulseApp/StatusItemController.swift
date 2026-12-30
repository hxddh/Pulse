import AppKit
import Observation
import PulseKit

/// Owns the macOS menu-bar status item (cached vector lamp with distinct amber failure state,
/// muted indicator, running count, live 15s wait-duration ticker, VoiceOver, and context menu).
@MainActor
package final class StatusItemController: NSObject {
    private let store: AppStore
    private let panelController: InboxPanelController
    private let workbenchController: WorkbenchWindowController
    private let statusItem: NSStatusItem
    private var announcedWaits: Set<SessionKey> = []
    private var wasMuted = false
    private var tickerTask: Task<Void, Never>?

    package init(
        store: AppStore,
        panelController: InboxPanelController,
        workbenchController: WorkbenchWindowController
    ) {
        self.store = store
        self.panelController = panelController
        self.workbenchController = workbenchController
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusButtonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }

        updateStatusItem()
        observeProjection()
        startWaitTicker()
    }

    package func stop() {
        tickerTask?.cancel()
        tickerTask = nil
    }

    package func togglePanel() {
        panelController.toggle(anchoredTo: statusItem.button)
    }

    package func openPanel(selectKey: SessionKey?) {
        panelController.open(anchoredTo: statusItem.button, selectKey: selectKey)
    }

    package func closePanel(backToApp: Bool) {
        panelController.close(restorePreviousApp: backToApp)
    }

    @objc private func statusButtonClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            panelController.close(restorePreviousApp: false)
            showContextMenu(from: sender)
        } else {
            togglePanel()
        }
    }

    private func observeProjection() {
        withObservationTracking {
            _ = store.projection
            _ = store.settings.quietUntilMs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateStatusItem()
                self?.observeProjection()
            }
        }
    }

    private func startWaitTicker() {
        tickerTask?.cancel()
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { break }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                if case .needsYou = self.store.projection.lamp {
                    self.updateStatusItem()
                } else if self.wasMuted || self.store.settings.isQuiet(at: nowMs) {
                    self.updateStatusItem()
                }
            }
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let proj = store.projection
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let isMuted = store.settings.isQuiet(at: nowMs)
        wasMuted = isMuted

        button.image = LampRenderer.statusBarImage(for: proj.lamp, isMuted: isMuted)

        switch proj.lamp {
        case .needsYou(let count, let oldestMs):
            if let oldestMs, nowMs - oldestMs >= 60_000 {
                let dur = store.l10n.relativeTime(sinceMs: oldestMs, nowMs: nowMs)
                button.title = " \(count) · \(dur)"
            } else {
                button.title = " \(count)"
            }
        case .ready(let count, _) where count > 1:
            button.title = " \(count)"
        case .active(let count) where count > 0:
            button.title = " \(count)"
        default:
            button.title = ""
        }

        let quietStr = isMuted
            ? store.l10n.relativeTime(sinceMs: nowMs, nowMs: store.settings.quietUntilMs)
            : nil
        let sentence = store.l10n.lampSentence(for: proj.lamp, quietRemaining: quietStr)
        button.toolTip = sentence
        button.setAccessibilityLabel(sentence)

        let waits = proj.items.filter { $0.record.status.isWaiting }
        if let newestWait = waits.last(where: { !announcedWaits.contains($0.record.key) }) {
            let msg = "\(newestWait.record.agent.shortName) \(store.l10n.statusBadge(newestWait.record.status))"
            NSAccessibility.post(element: button, notification: .announcementRequested, userInfo: [
                .announcement: msg,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
        announcedWaits = Set(waits.map(\.record.key))
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let l = store.l10n
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let openItem = NSMenuItem(title: l.openPulse, action: #selector(menuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let wbItem = NSMenuItem(title: l.openWorkbench, action: #selector(menuOpenWorkbench), keyEquivalent: "1")
        wbItem.target = self
        menu.addItem(wbItem)

        if let wait = store.projection.items.first(where: { $0.record.status.isWaiting }), wait.landingPlan.canJump {
            let jumpItem = NSMenuItem(title: l.jumpOldestWait, action: #selector(menuJumpWait), keyEquivalent: "")
            jumpItem.target = self
            menu.addItem(jumpItem)
        }

        if store.projection.readyCount > 0 {
            let seenTitle = "\(l.markAllSeen) (\(store.projection.readyCount))"
            let seenItem = NSMenuItem(title: seenTitle, action: #selector(menuMarkAllSeen), keyEquivalent: "")
            seenItem.target = self
            menu.addItem(seenItem)
        }

        menu.addItem(.separator())

        if store.settings.isQuiet(at: nowMs) {
            let unmute = NSMenuItem(title: l.unmute, action: #selector(menuUnmute), keyEquivalent: "")
            unmute.target = self
            menu.addItem(unmute)
        } else {
            let m30 = NSMenuItem(title: l.mute30m, action: #selector(menuMute30), keyEquivalent: "")
            m30.target = self
            let m60 = NSMenuItem(title: l.mute1h, action: #selector(menuMute60), keyEquivalent: "")
            m60.target = self
            menu.addItem(m30)
            menu.addItem(m60)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: l.settingsMenu, action: #selector(menuSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: l.quitMenu, action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuOpen() { openPanel(selectKey: nil) }
    @objc private func menuOpenWorkbench() { workbenchController.open(selectKey: store.selectedKey, tab: nil) }
    @objc private func menuJumpWait() {
        if let wait = store.projection.items.first(where: { $0.record.status.isWaiting }) {
            store.jumpToSession(wait)
        }
    }
    @objc private func menuMarkAllSeen() { store.markAllSeen() }
    @objc private func menuMute30() { store.muteNotifications(minutes: 30) }
    @objc private func menuMute60() { store.muteNotifications(minutes: 60) }
    @objc private func menuUnmute() { store.unmuteNotifications() }
    @objc private func menuSettings() { store.onOpenSettings?(nil) }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
