@_exported import PulseKit
import AppKit
import Darwin
import Foundation

package enum PulseBarMain {
    nonisolated(unsafe) private static var instanceGuard: SingleInstanceGuard?
    nonisolated(unsafe) private static var retainedDelegate: AppDelegate?

    @MainActor
    package static func main() {
        let args = ProcessInfo.processInfo.arguments

        if args.contains("--selftest") {
            Darwin.exit(PulseSelfTest.run() ? 0 : 1)
        }
        if args.contains("--status") {
            let output = StatusCLI.render(arguments: args)
            if !output.isEmpty {
                FileHandle.standardOutput.write(Data((output + "\n").utf8))
            }
            Darwin.exit(0)
        }
        if args.contains("--hook") {
            let stdinText = HookReceiver.readStdin()
            Darwin.exit(HookReceiver.run(arguments: args, stdin: stdinText))
        }

        let guardLock = SingleInstanceGuard()
        guard guardLock.acquire() else {
            SingleInstanceGuard.signalRunningInstance()
            Darwin.exit(0)
        }
        instanceGuard = guardLock

        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = AppStore()
    private var panelController: InboxPanelController?
    private var statusController: StatusItemController?
    private var reopenObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var lastActivationRefresh = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        let panel = InboxPanelController(store: store)
        let status = StatusItemController(store: store, panelController: panel)
        self.panelController = panel
        self.statusController = status

        store.onTogglePanel = { [weak status] in
            status?.togglePanel()
        }
        store.onOpenPanel = { [weak status] key, expand in
            status?.openPanel(selectKey: key, expand: expand)
        }
        store.onClosePanel = { [weak status] in
            status?.closePanel()
        }
        store.onOpenSettings = { [weak self] tab in
            guard let self else { return }
            SettingsWindowController.shared.show(store: self.store, tab: tab)
        }

        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: SingleInstanceGuard.reopenNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.statusController?.openPanel(selectKey: nil, expand: nil)
            }
        }

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastActivationRefresh) > 5 else { return }
                self.lastActivationRefresh = now
                self.store.refreshAll()
            }
        }

        store.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusController?.openPanel(selectKey: nil, expand: nil)
        return false
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Pulse")
        let aboutItem = NSMenuItem(title: store.l10n.isZh ? "关于 Pulse" : "About Pulse", action: #selector(openAbout), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: store.l10n.settingsMenu, action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: store.l10n.quitMenu, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Standard Edit menu so ⌘C / ⌘A / ⌘V work in NSTextView & Settings.
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show(store: store, tab: nil)
    }

    @objc private func openAbout() {
        SettingsWindowController.shared.show(store: store, tab: 2)
    }
}
