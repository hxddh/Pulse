// Settings: four clean controls on one page — Launch at login, Global
// shortcut, Quiet / Notifications, and Hooks connection — plus a minimal
// footer. `SettingsFace` renders a pure `SettingsModel` value.

import AppKit
import SwiftUI

@MainActor
struct SettingsView: View {
    let store: StatusStore

    init(store: StatusStore) {
        self.store = store
    }

    var body: some View {
        SettingsFace(
            model: store.settingsModel,
            focusToken: store.settingsFocus.token
        ) { action in
            store.performSettings(action)
        }
        .onAppear {
            store.probeHooks()
            store.refreshPresentAgents()
            store.refreshLoginItem()
            store.refreshAutomation()
            PulseNotify.refreshAuthorization()
        }
    }
}

@MainActor
extension StatusStore {
    var settingsModel: SettingsModel {
        var warning: String?
        if !previewFixtureActive, case .mismatch(let bundle) = PulseVersion.channel {
            warning = String(format: tr(.versionMismatchHint), PulseVersion.semver, bundle)
        } else if PulseVersion.distributionChannel == "preview" {
            warning = tr(.buildPreview)
        }
        let build = PulseVersion.buildLine
        let login = SettingsModel.loginLine(asked: settings.launchAtLogin, state: loginItem)
        let connections = self.connections
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var model = SettingsModel(
            lang: lang,
            launchAtLogin: login.isOn,
            loginNote: login.note,
            notifications: SettingsModel.notifications(notifyAuthorized),
            hooksStatus: hooksStatus.label(installed: connections.filter { $0.install.carriesHook }.count, lang: lang),
            hooksInstalled: connections.contains { $0.install.carriesHook },
            hooksBusy: hooksStatus.isWorking,
            hookAgents: SettingsModel.hookAgents(
                connections: connections,
                present: presentAgents,
                nowMs: nowMs,
                lang: lang
            ),
            absentAgents: SettingsModel.absentAgents(connections: connections, present: presentAgents),
            version: build.isEmpty ? PulseVersion.about : "\(PulseVersion.about) · \(build)",
            buildWarning: warning,
            focus: settingsFocus.target.map(SettingsModel.section(for:))
        )
        model.globalShortcut = settings.globalShortcut
        model.shortcutNote = SettingsModel.shortcutNote(
            on: settings.globalShortcut, registered: shortcutRegistered, choice: settings.shortcut, lang: lang
        )
        model.shortcutChoice = settings.shortcut
        model.automation = SettingsModel.automationLines(automation, lang: lang)
        model.quietRemaining = settings.quietRemaining(at: nowMs, lang: lang)
        let ping = SettingsModel.pingLine(hookPing, nowMs: nowMs, lang: lang)
        model.pingLine = ping?.text
        model.pingWarning = ping?.warning ?? false
        return model
    }

    var reportText: String {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let input = SettingsModel.ReportInput(
            version: PulseVersion.buildLine.isEmpty ? PulseVersion.about : "\(PulseVersion.about) · \(PulseVersion.buildLine)",
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            connections: connections,
            present: presentAgents,
            nowMs: nowMs,
            notifyAuthorized: notifyAuthorized,
            launchAtLogin: settings.launchAtLogin,
            loginItem: loginItem,
            sessions: rows.map { SettingsModel.ReportSession($0, facts: facts(for: $0.key)) },
            vitals: engine.vitals
        )
        return SettingsModel.report(input)
    }

    func copyReport() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(reportText, forType: .string)
        DebugLog.write("report copied")
    }

    func performSettings(_ action: SettingsModel.Action) {
        switch action {
        case .setLaunchAtLogin(let on): setLaunchAtLogin(on)
        case .openLoginItems: LoginItem.openSystemSettings()
        case .enableNotifications: PulseNotify.requestAuthorizationAfterUserAction()
        case .openNotificationSettings: PulseNotify.openSystemSettings()
        case .installHooks, .uninstallHooks:
            if let job = SettingsModel.hooksJob(action) { runHooks(job) }
        case .installAgent(let agent): runHooks(.install, agents: [agent])
        case .uninstallAgent(let agent): runHooks(.uninstall, agents: [agent])
        case .copyReport: copyReport()
        case .openReleases:
            if let url = URL(string: SettingsModel.releasesURL) { NSWorkspace.shared.open(url) }
        case .setGlobalShortcut(let on): setGlobalShortcut(on)
        case .testConnection: testHookConnection()
        case .setShortcut(let choice): setShortcut(choice)
        case .setQuiet(let minutes): setQuiet(minutes: minutes)
        case .resumeQuiet: resumeQuiet()
        case .openAutomationSettings: AutomationCheck.openSystemSettings()
        }
    }
}

// MARK: - SettingsFace (pure)

struct SettingsFace: View {
    let model: SettingsModel
    var focusToken: Int = 0
    let onAction: (SettingsModel.Action) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, model.lang) }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                generalSection.id(SettingsModel.Section.general)
                notificationsSection.id(SettingsModel.Section.notifications)
                hooksSection.id(SettingsModel.Section.hooks)
                aboutSection
            }
            .formStyle(.grouped)
            // `initial`: a window opened for one section scrolls to it on
            // its first appearance too.
            .onChange(of: focusToken, initial: true) { _, _ in
                guard let focus = model.focus else { return }
                withAnimation(PulseTheme.motion) { proxy.scrollTo(focus, anchor: .top) }
            }
        }
    }

    private var generalSection: some View {
        Section(t(.general)) {
            Toggle(t(.launchAtLogin), isOn: Binding(
                get: { model.launchAtLogin },
                set: { onAction(.setLaunchAtLogin($0)) }
            ))
            if let note = model.loginNote {
                HStack {
                    Text(t(note == .needsApproval ? .loginItemNeedsApproval : .loginItemFailed))
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(PulseTheme.warning)
                    Spacer()
                    if note == .needsApproval {
                        Button(t(.openLoginItems)) { onAction(.openLoginItems) }
                    }
                }
            }
            Toggle(String(format: t(.settingsShortcut), model.shortcutChoice.display), isOn: Binding(
                get: { model.globalShortcut },
                set: { onAction(.setGlobalShortcut($0)) }
            ))
            if model.globalShortcut {
                // A labelled pop-up, as System Settings offers a choice.
                Picker(t(.settingsShortcutChoice), selection: Binding(
                    get: { model.shortcutChoice },
                    set: { onAction(.setShortcut($0)) }
                )) {
                    ForEach(ShortcutChoice.allCases, id: \.self) { choice in
                        Text(choice.display).tag(choice)
                    }
                }
                .pickerStyle(.menu)
            }
            if let note = model.shortcutNote {
                Text(note)
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(PulseTheme.warning)
            }
        }
    }

    private var notificationsSection: some View {
        Section(t(.notificationsSection)) {
            switch model.notifications {
            case .allowed:
                LabeledContent {
                    Button(t(.openNotificationSettings)) { onAction(.openNotificationSettings) }
                } label: {
                    Text(t(.notifyAllowed)).foregroundStyle(.secondary)
                }
            case .denied:
                LabeledContent {
                    Button(t(.openNotificationSettings)) { onAction(.openNotificationSettings) }
                } label: {
                    Text(t(.notifyDenied)).foregroundStyle(PulseTheme.warning)
                }
            case .notAsked:
                LabeledContent {
                    Button(t(.enableNotifications)) { onAction(.enableNotifications) }
                        .buttonStyle(.borderedProminent)
                } label: {
                    Text(t(.notifyNotConfigured)).foregroundStyle(.secondary)
                }
            }
            if let remaining = model.quietRemaining {
                LabeledContent {
                    Button(t(.quietResume)) { onAction(.resumeQuiet) }
                } label: {
                    Text(String(format: t(.quietActiveBadge), remaining))
                }
            } else {
                // One pop-up rather than a row of buttons: off until chosen.
                Picker(t(.quietNotifications), selection: Binding(
                    get: { 0 },
                    set: { minutes in if minutes > 0 { onAction(.setQuiet(minutes)) } }
                )) {
                    Text(t(.quietOff)).tag(0)
                    Divider()
                    Text(t(.quietFor30m)).tag(30)
                    Text(t(.quietFor1h)).tag(60)
                }
                .pickerStyle(.menu)
            }
        }
    }

    private var hooksSection: some View {
        Section {
            HStack(spacing: PulseTheme.Space.s) {
                Button(t(.installHooks)) { onAction(.installHooks) }
                    .buttonStyle(.borderedProminent)
                Spacer()
                Button(t(.settingsTestConnection)) { onAction(.testConnection) }
                if model.hooksInstalled {
                    // The destructive "all" lives one click away, never
                    // beside the default button.
                    moreMenu {
                        Button(t(.uninstallHooks), role: .destructive) { onAction(.uninstallHooks) }
                    }
                }
            }
            .disabled(model.hooksBusy)
            Text(model.hooksStatus)
                .font(PulseTheme.Font.caption)
                .foregroundStyle(.secondary)
            if let pingLine = model.pingLine {
                Text(pingLine)
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(model.pingWarning ? PulseTheme.warning : .secondary)
            }
            ForEach(model.hookAgents) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: PulseTheme.Space.s) {
                        AgentIconView(id: item.agent)
                        Text(item.agent.displayName)
                        Spacer()
                        Text(item.state)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(item.tone == .warning ? PulseTheme.warning : .secondary)
                        // A row shows only the button it needs; removing is
                        // in its menu, as a list in System Settings does.
                        if item.installed {
                            if item.connection.install.needsUpdate {
                                Button(t(.updateOne)) { onAction(.installAgent(item.agent)) }
                            }
                            moreMenu {
                                Button(t(.removeOne), role: .destructive) { onAction(.uninstallAgent(item.agent)) }
                            }
                        } else {
                            Button(t(.installOne)) { onAction(.installAgent(item.agent)) }
                        }
                    }
                    .disabled(model.hooksBusy)
                    if let noWaits = item.noWaits {
                        Text(noWaits)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !item.detail.isEmpty {
                        Text(item.detail)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let notUsed = item.notUsed {
                        Text(notUsed)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
            }
            if let absent = SettingsModel.absentLine(model.absentAgents, lang: model.lang) {
                Text(absent)
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.automation) { line in
                HStack {
                    Text(line.name)
                        .font(PulseTheme.Font.caption)
                    Spacer()
                    Text(line.text)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(line.warning ? PulseTheme.warning : .secondary)
                    if line.warning {
                        Button(t(.openAutomationSettings)) { onAction(.openAutomationSettings) }
                    }
                }
            }
        } header: {
            Text(t(.settingsHooksSection))
        } footer: {
            Text(t(.hooksHint))
                .font(PulseTheme.Font.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// A borderless ellipsis pop-up for a row's secondary actions.
    private func moreMenu<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Menu(content: content) {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(t(.moreActions))
        .accessibilityLabel(t(.moreActions))
    }

    private var aboutSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
                    Text(model.version)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let warning = model.buildWarning {
                        Text(warning)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(PulseTheme.warning)
                    }
                }
                Spacer()
                Button(t(.copyReport)) { onAction(.copyReport) }
                Button(t(.releases)) { onAction(.openReleases) }
            }
        }
    }
}

/// AppKit-hosted settings window — reliable for LSUIElement / accessory apps.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private(set) var window: NSWindow?
    private var hosting: NSHostingController<SettingsView>?
    private(set) var isOpen = false

    func show(store: StatusStore) {
        if let window, let hosting {
            hosting.rootView = SettingsView(store: store)
            window.title = store.tr(.settingsTitle)
            present(window)
            return
        }

        let root = SettingsView(store: store)
        let host = NSHostingController(rootView: root)
        let win = NSWindow(contentViewController: host)
        win.title = store.tr(.settingsTitle)
        win.identifier = NSUserInterfaceItemIdentifier("pulse-settings")
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 480, height: 540))
        win.contentMinSize = NSSize(width: 440, height: 380)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hosting = host
        window = win
        present(win)
    }

    private func present(_ window: NSWindow) {
        isOpen = true
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp?.activate()
        DispatchQueue.main.async {
            if !window.isKeyWindow {
                if NSApp?.activationPolicy() != .regular {
                    NSApp?.setActivationPolicy(.regular)
                }
                window.makeKeyAndOrderFront(nil)
                NSApp?.activate()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if SettingsWindowController.shared.isOpen { return }
            if NSApp?.activationPolicy() != .accessory {
                NSApp?.setActivationPolicy(.accessory)
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        isOpen = true
    }
}
