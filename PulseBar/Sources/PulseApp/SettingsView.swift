import AppKit
import PulseKit
import SwiftUI

/// Settings: General · Agents · About, as every Mac app has them: a tab controller with its icons in the toolbar.
@MainActor
package final class SettingsWindowController: NSObject, NSWindowDelegate {
    package static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    package func show(store: AppStore, tab: Int? = nil) {
        if window == nil { build(store) }
        if let tab { tabs?.selectedTabViewItemIndex = tab }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func build(_ store: AppStore) {
        let l = store.l10n
        let controller = NSTabViewController()
        controller.tabStyle = .toolbar
        for (pane, title, symbol) in [
            (SettingsPane.general, l.tabGeneral, "gearshape"), (.agents, l.tabAgents, "terminal"), (.about, l.tabAbout, "info.circle"),
        ] {
            let page = NSHostingController(rootView: SettingsRootView(store: store, pane: pane))
            page.sizingOptions = []
            page.title = title
            let item = NSTabViewItem(viewController: page)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            controller.addTabViewItem(item)
        }
        let win = NSWindow(contentViewController: controller)
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.toolbarStyle = .preference
        win.setContentSize(NSSize(width: 560, height: 600))
        win.contentMinSize = NSSize(width: 520, height: 440)
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.center()
        tabs = controller
        window = win
    }

    package func windowWillClose(_ notification: Notification) {
        window = nil
        tabs = nil
    }
}

private enum SettingsPane { case general, agents, about }

private struct SettingsRootView: View {
    @Bindable var store: AppStore
    let pane: SettingsPane
    @State private var copiedDiagnostics = false

    var body: some View {
        switch pane {
        case .general: generalTab
        case .agents: agentsTab
        case .about: aboutTab
        }
    }

    // MARK: - General

    private var generalTab: some View {
        let l = store.l10n
        return Form {
            Section {
                Toggle(l.launchAtLogin, isOn: Binding(
                    get: { store.loginItemStatus == .enabled || store.loginItemStatus == .requiresApproval },
                    set: { store.setLaunchAtLogin($0) }
                ))
                if store.loginItemStatus == .requiresApproval {
                    LabeledContent {
                        openSystemSettings("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
                    } label: {
                        warning(l.loginNeedsApproval)
                    }
                }
                Toggle(l.globalShortcut, isOn: setting(\.shortcutEnabled))
                if store.settings.shortcutEnabled {
                    ShortcutRecorderRow(
                        label: store.settings.customShortcut?.displayLabel ?? store.settings.shortcut.label,
                        isDefault: store.settings.customShortcut == nil && store.settings.shortcut == PulseSettings().shortcut,
                        l10n: l,
                        onRecord: { recorded in store.updateSetting { $0.customShortcut = recorded } },
                        onReset: {
                            store.updateSetting {
                                $0.customShortcut = nil
                                $0.shortcut = PulseSettings().shortcut
                            }
                        }
                    )
                    if store.shortcutConflict { warning(l.shortcutTaken) }
                }
            }

            Section(l.notificationsSection) {
                if store.notificationAuth == .notDetermined {
                    LabeledContent(l.notificationsNotAsked) { Button(l.turnOn) { store.requestNotificationPermission() } }
                } else if store.notificationAuth == .denied {
                    LabeledContent {
                        openSystemSettings("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
                    } label: {
                        warning(l.notificationsOff)
                    }
                }
                Picker(l.notifyWhenDone, selection: Binding(
                    get: { store.settings.notifyLongTurns ? store.settings.longTurnThresholdSec : -1 },
                    set: { seconds in
                        store.updateSetting {
                            $0.notifyLongTurns = seconds >= 0
                            if seconds >= 0 { $0.longTurnThresholdSec = seconds }
                        }
                    }
                )) {
                    ForEach(Set([0, 60, 300, store.settings.longTurnThresholdSec]).sorted(), id: \.self) { seconds in
                        Text(l.notifyAfter(seconds: seconds)).tag(seconds)
                    }
                    Text(l.never).tag(-1)
                }
                Toggle(l.notifySoundLabel, isOn: Binding(
                    get: { store.settings.notifySound || store.settings.notifyFailureSound },
                    set: { on in
                        store.updateSetting {
                            $0.notifySound = on
                            $0.notifyFailureSound = on
                        }
                    }
                ))
            }

            Section(l.openingSection) {
                Picker(l.editorLabel, selection: setting(\.preferredEditorBundle)) {
                    Text(l.automatic).tag("")
                    ForEach(Self.editors.filter { $0.id == store.settings.preferredEditorBundle || Self.installedEditorIDs.contains($0.id) }) {
                        Text($0.name).tag($0.id)
                    }
                }
                // Allowed in another app, and told to nobody: looked at again while this is open.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    let allowed = TerminalFocus.isAccessibilityTrusted()
                    LabeledContent {
                        if allowed {
                            Text(l.allowed).foregroundStyle(.secondary)
                        } else {
                            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                TerminalFocus.requestAccessibility()
                            }
                        }
                    } label: {
                        Text(l.accessibilityLabel)
                        Text(allowed ? l.accessibilityAllowedHint : l.accessibilityHint)
                    }
                }
            }

            Section {
                Toggle(isOn: setting(\.transcriptEnrichment)) {
                    Text(l.transcriptEnrichment)
                    Text(l.transcriptEnrichmentHint)
                }
                LabeledContent {
                    switch store.cliSymlinkState {
                    case .installed: Button(l.cliRemoveButton) { store.removeCLISymlink() }
                    case .notInstalled: Button(l.cliInstallButton) { store.installCLISymlink() }
                    case .conflict: EmptyView()
                    }
                } label: {
                    Text(l.cliSectionTitle)
                    if case .conflict = store.cliSymlinkState {
                        Text(l.cliConflict).foregroundStyle(.orange)
                    } else {
                        Text(store.cliSymlinkState == .installed ? l.cliInstalledHint : l.cliHint)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private struct Editor: Identifiable {
        let name: String
        let id: String
    }

    private static let editors = [
        Editor(name: "Cursor / Grok Build", id: "com.todesktop.230313mzl4w4u92"), Editor(name: "VS Code", id: "com.microsoft.VSCode"),
        Editor(name: "Windsurf", id: "com.exafunction.windsurf"), Editor(name: "Zed", id: "dev.zed.Zed"),
        Editor(name: "Xcode", id: "com.apple.dt.Xcode"), Editor(name: "Sublime Text", id: "com.sublimetext.4"),
    ]

    private static let installedEditorIDs: Set<String> = Set(
        editors.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }.map(\.id)
    )

    private func setting<Value: Sendable>(_ path: WritableKeyPath<PulseSettings, Value> & Sendable) -> Binding<Value> {
        Binding(get: { store.settings[keyPath: path] }, set: { value in store.updateSetting { $0[keyPath: path] = value } })
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.orange)
    }

    private func openSystemSettings(_ address: String, first: @escaping @MainActor () -> Void = {}) -> some View {
        Button(store.l10n.openSystemSettings) {
            first()
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: - Agents

    private var agentsTab: some View {
        let l = store.l10n
        let isHere = { (agent: AgentConnection) in agent.presentOnMac || agent.state != .notInstalled }
        return TimelineView(.periodic(from: .now, by: 30)) { context in
            let nowMs = Int64(context.date.timeIntervalSince1970 * 1000)
            Form {
                if store.connections.contains(where: isHere) {
                    Section {
                        ForEach(store.connections.filter(isHere)) { agentRow($0, nowMs: nowMs) }
                    } header: {
                        HStack {
                            Text(l.agentsHere)
                            Spacer()
                            Button(l.connectAll) { store.connectAllPresent() }
                                .controlSize(.small)
                                .disabled(store.isInstallingHooks)
                        }
                    } footer: {
                        if let problem = store.connectionProblem { warning(problem) }
                    }
                }

                if !store.connections.allSatisfy(isHere) {
                    Section(l.agentsElsewhere) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 10) {
                            ForEach(store.connections.filter { !isHere($0) }) { other in
                                HStack(spacing: 8) {
                                    AgentTile(agent: other.agent, size: 24, l10n: l).accessibilityHidden(true)
                                    Text(other.agent.displayName).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    LabeledContent {
                        Button(l.testConnection) { store.runConnectionTest() }
                    } label: {
                        Text(l.testConnectionLabel)
                        if let result = store.connectionTestResult { Text(result) }
                    }
                    LabeledContent(l.reportLabel) {
                        Button(copiedDiagnostics ? l.copied : l.copyText) {
                            store.copyDiagnosticsReport()
                            copiedDiagnostics = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copiedDiagnostics = false
                            }
                        }
                    }
                    LabeledContent {
                        Button(l.disconnectAll, role: .destructive) { store.disconnectAll() }
                            .disabled(store.isInstallingHooks)
                    } label: {
                        Text(l.disconnectLabel)
                        Text(l.disconnectHint)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func agentRow(_ connection: AgentConnection, nowMs: Int64) -> some View {
        let l = store.l10n
        let isOn = connection.state == .installed || connection.state.isNeedsUpdate
        return HStack(spacing: 10) {
            if connection.state.isOutdated {
                Button(l.update) { store.toggleAgentConnection(connection.agent, install: true) }
                    .controlSize(.small)
                    .disabled(store.isInstallingHooks)
            }
            Toggle(isOn: Binding(get: { isOn }, set: { store.toggleAgentConnection(connection.agent, install: $0) })) {
                Label {
                    Text(connection.agent.displayName)
                    Text(l.connectionStatus(connection, nowMs: nowMs))
                        .foregroundStyle(connection.needsAttention ? Color.orange : Color.secondary)
                } icon: {
                    AgentTile(agent: connection.agent, size: 28, l10n: l).accessibilityHidden(true)
                }
            }
            .disabled(store.isInstallingHooks || (!connection.presentOnMac && !isOn))
        }
    }

    // MARK: - About Tab

    private var aboutTab: some View {
        let l = store.l10n
        return VStack(spacing: 6) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 112)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("Pulse")
                .font(.title.weight(.semibold))
            Text("\(PulseVersion.displayVersion) (\(PulseVersion.gitCommit))")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(l.aboutLine)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            Button(l.releasesLink) {
                NSWorkspace.shared.open(PulseVersion.releasesURL)
            }
            .padding(.top, 14)
            Text(l.updatesHint)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shortcut

private struct ShortcutRecorderRow: View {
    let label: String
    let isDefault: Bool
    let l10n: L10n
    let onRecord: (CustomShortcut) -> Void
    let onReset: () -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        LabeledContent(l10n.shortcutLabel) {
            if isRecording {
                Text(l10n.pressShortcut).foregroundStyle(.secondary)
                Button(l10n.cancel) { stopRecording() }
            } else {
                Text(label)
                if !isDefault { Button(l10n.useDefault) { onReset() } }
                Button(l10n.change) { startRecording() }
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === NSApp.keyWindow else { return event }
            if event.keyCode == 53 { // Esc cancels
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // ⇧ alone would take a capital letter from every other app.
            guard !flags.subtracting(.shift).isEmpty else { return nil }
            let mods = GlobalShortcut.carbonModifiers(from: flags)
            let code = UInt32(event.keyCode)
            let label = GlobalShortcut.displayLabel(keyCode: code, carbonModifiers: mods)
            onRecord(CustomShortcut(keyCode: code, carbonModifiers: mods, displayLabel: label))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        isRecording = false
    }
}
