// Settings: three pages behind a toolbar, as the system's own apps have —
// General, Agents, About. `SettingsFace` renders one page of a pure
// `SettingsModel`.

import AppKit
import SwiftUI

@MainActor
struct SettingsView: View {
    let store: StatusStore
    let page: SettingsModel.Page

    var body: some View {
        SettingsFace(model: store.settingsModel, page: page) { action in
            store.performSettings(action)
        }
        .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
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
            focus: settingsFocus.target.map(SettingsModel.page(for:))
        )
        model.globalShortcut = settings.globalShortcut
        model.resultBanners = settings.resultBanners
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
        case .setResultBanners(let on): set(\.resultBanners, on)
        case .openAutomationSettings: AutomationCheck.openSystemSettings()
        }
    }
}

// MARK: - SettingsFace (pure)

struct SettingsFace: View {
    let model: SettingsModel
    let page: SettingsModel.Page
    @State var diagnosticsOpen = false
    let onAction: (SettingsModel.Action) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, model.lang) }

    var body: some View {
        Form {
            switch page {
            case .general:
                generalSection
                notificationsSection
            case .agents:
                agentsSection
                diagnosticsSection
            case .about:
                aboutSection
            }
        }
        .formStyle(.grouped)
    }

    private var generalSection: some View {
        Section {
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
            Toggle(isOn: Binding(
                get: { model.resultBanners },
                set: { onAction(.setResultBanners($0)) }
            )) {
                Text(t(.resultBanners))
                Text(t(.resultBannersHint))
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

    private var agentsSection: some View {
        Section {
            ForEach(model.hookAgents) { item in
                HStack(spacing: PulseTheme.Space.m) {
                    AgentIconView(id: item.agent, size: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.agent.displayName)
                        Text(item.state)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(item.tone == .warning ? PulseTheme.warning : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: PulseTheme.Space.s)
                    if item.connection.install.needsUpdate {
                        Button(t(.updateOne)) { onAction(.installAgent(item.agent)) }
                            .controlSize(.small)
                    }
                    Toggle(item.agent.displayName, isOn: Binding(
                        get: { item.installed },
                        set: { onAction($0 ? .installAgent(item.agent) : .uninstallAgent(item.agent)) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
            }
            .disabled(model.hooksBusy)
        } header: {
            HStack {
                Text(t(.agentsSection))
                Spacer()
                if model.canConnectMore {
                    Button(t(.installHooks)) { onAction(.installHooks) }
                        .controlSize(.small)
                        .disabled(model.hooksBusy)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
                Text(t(.hooksHint))
                if let absent = SettingsModel.absentLine(model.absentAgents, lang: model.lang) {
                    Text(absent)
                }
            }
            .font(PulseTheme.Font.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What was heard and why something was not: only when it is looked for.
    private var diagnosticsSection: some View {
        Section {
            DisclosureGroup(t(.diagnostics), isExpanded: $diagnosticsOpen) {
                VStack(alignment: .leading, spacing: PulseTheme.Space.m) {
                    LabeledContent {
                        Button(t(.settingsTestConnection)) { onAction(.testConnection) }
                    } label: {
                        Text(model.hooksStatus)
                        if let pingLine = model.pingLine {
                            Text(pingLine)
                                .foregroundStyle(model.pingWarning ? PulseTheme.warning : .secondary)
                        }
                    }
                    ForEach(model.hookAgents) { item in
                        let lines = [item.noWaits, item.detail, item.notUsed].compactMap { $0 }.filter { !$0.isEmpty }
                        if !lines.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.agent.displayName)
                                Text(lines.joined(separator: "\n"))
                                    .font(PulseTheme.Font.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    ForEach(model.automation) { line in
                        LabeledContent {
                            if line.warning {
                                Button(t(.openAutomationSettings)) { onAction(.openAutomationSettings) }
                            }
                        } label: {
                            Text(line.name)
                            Text(line.text).foregroundStyle(line.warning ? PulseTheme.warning : .secondary)
                        }
                    }
                    HStack {
                        Button(t(.copyReport)) { onAction(.copyReport) }
                        Spacer()
                        if model.hooksInstalled {
                            Button(t(.uninstallHooks), role: .destructive) { onAction(.uninstallHooks) }
                                .disabled(model.hooksBusy)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, PulseTheme.Space.s)
            }
        }
    }

    private var aboutSection: some View {
        Section {
            VStack(spacing: PulseTheme.Space.s) {
                Image(nsImage: NSApp?.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text(model.version)
                    .font(PulseTheme.Font.heading)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.center)
                if let warning = model.buildWarning {
                    Text(warning)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(PulseTheme.warning)
                        .multilineTextAlignment(.center)
                }
                Button(t(.releases)) { onAction(.openReleases) }
                    .padding(.top, PulseTheme.Space.xs)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, PulseTheme.Space.m)
        }
    }
}

/// AppKit-hosted settings window — reliable for LSUIElement / accessory apps.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    static let size = NSSize(width: 480, height: 460)

    private(set) var window: NSWindow?
    private let tabs = NSTabViewController()
    /// The deep link last followed: a plain ⌘, stays on the page it was on.
    private var followed = 0
    private(set) var isOpen = false

    func show(store: StatusStore) {
        let window = self.window ?? make(store: store)
        let focus = store.settingsFocus
        if focus.token != followed, let target = focus.target {
            followed = focus.token
            select(SettingsModel.page(for: target))
        }
        present(window)
    }

    func select(_ page: SettingsModel.Page) {
        guard let index = SettingsModel.Page.allCases.firstIndex(of: page), index < tabs.tabViewItems.count else { return }
        tabs.selectedTabViewItemIndex = index
    }

    private func make(store: StatusStore) -> NSWindow {
        // The system's own toolbar tabs; the window's title follows the page.
        tabs.tabStyle = .toolbar
        for page in SettingsModel.Page.allCases {
            let host = NSHostingController(rootView: SettingsView(store: store, page: page))
            host.sizingOptions = [.preferredContentSize]
            host.title = SettingsModel.title(page, lang: store.lang)
            let item = NSTabViewItem(viewController: host)
            item.label = SettingsModel.title(page, lang: store.lang)
            item.image = NSImage(systemSymbolName: SettingsModel.symbol(page), accessibilityDescription: nil)
            tabs.addTabViewItem(item)
        }
        let win = NSWindow(contentViewController: tabs)
        win.identifier = NSUserInterfaceItemIdentifier("pulse-settings")
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.toolbarStyle = .preference
        win.setContentSize(Self.size)
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window = win
        return win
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
