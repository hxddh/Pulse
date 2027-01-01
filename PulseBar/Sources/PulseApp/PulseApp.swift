@_exported import PulseKit
import AppKit
import Darwin
import Foundation

package enum PulseBarMain {
    @MainActor private static var instanceGuard: SingleInstanceGuard?
    @MainActor private static var retainedDelegate: AppDelegate?

    @MainActor
    package static func main() {
        let args = ProcessInfo.processInfo.arguments

        if args.contains("--selftest") {
            Darwin.exit(PulseSelfTest.run() ? 0 : 1)
        }
        if args.contains("--status") || args.contains("status") || args.contains("doctor") || args.contains("--doctor") || args.contains("diff") || args.contains("--diff") {
            let output = StatusCLI.render(arguments: args)
            if !output.isEmpty {
                try? FileHandle.standardOutput.write(contentsOf: Data((output + "\n").utf8))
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
    private var workbenchController: WorkbenchWindowController?
    private var statusController: StatusItemController?
    private var reopenObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var lastActivationRefresh = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        let panel = InboxPanelController(store: store)
        let workbench = WorkbenchWindowController(store: store)
        let status = StatusItemController(store: store, panelController: panel, workbenchController: workbench)
        self.panelController = panel
        self.workbenchController = workbench
        self.statusController = status

        store.onTogglePanel = { [weak status] in
            status?.togglePanel()
        }
        store.onFirstLaunch = { [weak status] in
            Task { @MainActor in
                // Once the menu bar has given the lamp its place.
                try? await Task.sleep(for: .milliseconds(600))
                status?.openPanel(selectKey: nil)
            }
        }
        store.onClosePanel = { [weak status] backToApp in
            status?.closePanel(backToApp: backToApp)
        }
        store.isWorkbenchOnScreen = { [weak workbench] in workbench?.isOnScreen ?? false }
        store.onOpenWorkbench = { [weak workbench] key, tab in
            workbench?.open(selectKey: key, tab: tab)
        }
        store.onCloseWorkbench = { [weak workbench] in
            workbench?.close()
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
                self?.statusController?.openPanel(selectKey: nil)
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
        statusController?.stop()
        store.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusController?.openPanel(selectKey: nil)
        return false
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let l = store.l10n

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

        // Complete standard Edit menu so Undo/Redo/Cut/Copy/Paste/Select All work natively in every text field & viewer.
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: l.isZh ? "编辑" : "Edit")
        editMenu.addItem(NSMenuItem(title: l.isZh ? "撤销" : "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: l.isZh ? "重做" : "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: l.isZh ? "剪切" : "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: l.isZh ? "拷贝" : "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: l.isZh ? "粘贴" : "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: l.isZh ? "全选" : "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(.separator())
        let find = NSMenuItem(title: l.isZh ? "查找…" : "Find…", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        editMenu.addItem(find)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: l.isZh ? "窗口" : "Window")
        let wbItem = NSMenuItem(title: store.l10n.openWorkbench, action: #selector(openWorkbenchWindow), keyEquivalent: "1")
        wbItem.target = self
        windowMenu.addItem(wbItem)
        windowMenu.addItem(.separator())
        windowMenu.addItem(NSMenuItem(title: l.isZh ? "关闭" : "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openWorkbenchWindow() {
        workbenchController?.open(selectKey: store.selectedKey, tab: nil)
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show(store: store, tab: nil)
    }

    @objc private func openAbout() {
        SettingsWindowController.shared.show(store: store, tab: 2)
    }
}
