import AppKit
import PulseKit
import SwiftUI

/// Resizable native macOS Settings window (General · Agents · About) with live relative timestamps.
@MainActor
package final class SettingsWindowController: NSObject, NSWindowDelegate {
    package static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var selectedTab = 0

    package var isOpen: Bool {
        window?.isVisible ?? false
    }

    package func show(store: AppStore, tab: Int? = nil) {
        if let tab { selectedTab = tab }
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let root = SettingsRootView(store: store, initialTab: selectedTab)
        let hosting = NSHostingController(rootView: root)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = store.l10n.isZh ? "Pulse 设置" : "Pulse Settings"
        win.minSize = NSSize(width: 520, height: 460)
        win.contentViewController = hosting
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.center()
        self.window = win

        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    package func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private struct SettingsRootView: View {
    @Bindable var store: AppStore
    @State var tab: Int
    @State private var diagnosticsExpanded = false

    init(store: AppStore, initialTab: Int) {
        self.store = store
        self._tab = State(initialValue: initialTab)
    }

    var body: some View {
        let l = store.l10n
        TabView(selection: $tab) {
            generalTab
                .tabItem { Label(l.tabGeneral, systemImage: "gearshape") }
                .tag(0)
            agentsTab
                .tabItem { Label(l.tabAgents, systemImage: "cpu") }
                .tag(1)
            aboutTab
                .tabItem { Label(l.tabAbout, systemImage: "info.circle") }
                .tag(2)
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 460)
    }

    // MARK: - General Tab

    private var generalTab: some View {
        let l = store.l10n
        return Form {
            Section {
                Toggle(l.launchAtLogin, isOn: Binding(
                    get: { store.loginItemStatus == .enabled || store.loginItemStatus == .requiresApproval },
                    set: { store.setLaunchAtLogin($0) }
                ))
                if store.loginItemStatus == .requiresApproval {
                    Text(l.isZh ? "macOS 正在等待你在「系统设置 → 登录项」里允许 Pulse。" : "macOS is waiting for approval in System Settings → Login Items.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Toggle(l.globalShortcut, isOn: Binding(
                    get: { store.settings.shortcutEnabled },
                    set: { enabled in store.updateSetting { $0.shortcutEnabled = enabled } }
                ))
                if store.settings.shortcutEnabled {
                    Picker(l.isZh ? "快捷键" : "Shortcut", selection: Binding(
                        get: { store.settings.shortcut },
                        set: { preset in store.updateSetting { $0.shortcut = preset } }
                    )) {
                        ForEach(ShortcutPreset.allCases, id: \.self) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }
                    if store.shortcutConflict {
                        Text(l.isZh ? "该快捷键已被其他应用占用，请更换组合。" : "Shortcut is already in use by another app.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section(l.isZh ? "通知" : "Notifications") {
                HStack {
                    Text(notificationStatusText)
                        .foregroundStyle(store.notificationAuth == .denied ? Color.orange : Color.secondary)
                    Spacer()
                    if store.notificationAuth == .notDetermined {
                        Button(l.isZh ? "启用通知" : "Enable") {
                            store.requestNotificationPermission()
                        }
                    } else if store.notificationAuth == .denied {
                        Button(l.isZh ? "打开系统设置" : "Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }

                Toggle(l.notifyLongTurns, isOn: Binding(
                    get: { store.settings.notifyLongTurns },
                    set: { v in store.updateSetting { $0.notifyLongTurns = v } }
                ))
            }

            Section(l.isZh ? "本地会话补全" : "Session Enrichment") {
                Toggle(l.transcriptEnrichment, isOn: Binding(
                    get: { store.settings.transcriptEnrichment },
                    set: { v in store.updateSetting { $0.transcriptEnrichment = v } }
                ))
                Text(l.transcriptEnrichmentHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(l.cliSectionTitle) {
                HStack {
                    switch store.cliSymlinkState {
                    case .installed:
                        Label("~/.local/bin/pulse", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout.monospaced())
                        Spacer()
                        Button(l.cliRemoveButton) {
                            store.removeCLISymlink()
                        }
                    case .notInstalled:
                        Text(l.isZh ? "未安装命令行软链" : "CLI symlink not installed")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(l.cliInstallButton) {
                            store.installCLISymlink()
                        }
                    case .conflict(let reason):
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Text(l.cliHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var notificationStatusText: String {
        let l = store.l10n
        switch store.notificationAuth {
        case .authorized: return l.isZh ? "通知已开启" : "Notifications authorized"
        case .denied: return l.isZh ? "通知已在系统设置中被关闭" : "Notifications disabled in System Settings"
        case .notDetermined: return l.isZh ? "尚未授权通知" : "Notifications not yet authorized"
        case .unknown: return l.isZh ? "通知状态未知" : "Notification status unknown"
        }
    }

    // MARK: - Agents Tab (Tier 1 + Tier 2 + Live Timestamps)

    private var agentsTab: some View {
        let l = store.l10n
        let tier1 = store.connections.filter { $0.agent.tier == .tier1 }
        let tier2 = store.connections.filter { $0.agent.tier == .tier2 }

        return TimelineView(.periodic(from: .now, by: 10)) { context in
            let nowMs = Int64(context.date.timeIntervalSince1970 * 1000)
            Form {
                Section {
                    HStack {
                        Text(l.tier1Title).font(.headline)
                        Spacer()
                        Button(l.connectAll) { store.connectAllPresent() }
                            .disabled(store.isInstallingHooks)
                    }
                    ForEach(tier1) { conn in
                        agentRow(conn, nowMs: nowMs)
                    }
                }

                Section(l.tier2Title) {
                    ForEach(tier2) { conn in
                        agentRow(conn, nowMs: nowMs)
                    }
                }

                Section {
                    DisclosureGroup(l.diagnosticsSection, isExpanded: $diagnosticsExpanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Button(l.testConnection) { store.runConnectionTest() }
                                Button(l.copyReport) { store.copyDiagnosticsReport() }
                                Spacer()
                                Button(l.disconnectAll, role: .destructive) { store.disconnectAll() }
                                    .disabled(store.isInstallingHooks)
                            }
                            if let res = store.connectionTestResult {
                                Text(res)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(store.connections.filter { $0.presentOnMac || $0.state != .notInstalled }) { conn in
                                HStack {
                                    Text(conn.agent.displayName).font(.caption.weight(.medium))
                                    if !conn.agent.reportsWaits {
                                        Text("· \(l.noWaitsSupported)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let ms = conn.diagnostic.lastHeardMs {
                                        Text("\(conn.diagnostic.lastHeardEvent ?? "event") · \(l.relativeTime(sinceMs: ms, nowMs: nowMs))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(l.isZh ? "未收到事件" : "Nothing heard")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func agentRow(_ conn: AgentConnection, nowMs: Int64) -> some View {
        let isOn = conn.state == .installed || (ifNeedsUpdate(conn.state))
        return HStack(spacing: 10) {
            if let img = PulseResources.agentIcon(for: conn.agent) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(conn.agent.displayName)
                    if !conn.presentOnMac {
                        Text(store.l10n.isZh ? "未检测到" : "Not found")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                Text(connectionSubtitle(conn, nowMs: nowMs))
                    .font(.caption)
                    .foregroundStyle(isWarningState(conn) ? Color.orange : Color.secondary)
            }
            Spacer()
            if case .needsUpdate = conn.state {
                Button(store.l10n.isZh ? "更新" : "Update") {
                    store.toggleAgentConnection(conn.agent, install: true)
                }
                .controlSize(.small)
                .disabled(store.isInstallingHooks)
            }
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { store.toggleAgentConnection(conn.agent, install: $0) }
            ))
            .labelsHidden()
            .disabled(store.isInstallingHooks || (!conn.presentOnMac && !isOn))
        }
    }

    private func ifNeedsUpdate(_ state: InstallState) -> Bool {
        if case .needsUpdate = state { return true }
        return false
    }

    private func isWarningState(_ conn: AgentConnection) -> Bool {
        switch conn.state {
        case .failed, .needsUpdate: return true
        default: return conn.caveat != nil && conn.caveat != "installed — nothing heard yet"
        }
    }

    private func connectionSubtitle(_ conn: AgentConnection, nowMs: Int64) -> String {
        let l = store.l10n
        switch conn.state {
        case .installed:
            if let caveat = conn.caveat { return caveat }
            if let ms = conn.diagnostic.lastHeardMs {
                return l.isZh ? "已连接 · 最近活动 \(l.relativeTime(sinceMs: ms, nowMs: nowMs))" : "Connected · last heard \(l.relativeTime(sinceMs: ms, nowMs: nowMs))"
            }
            return l.isZh ? "已连接" : "Connected"
        case .needsUpdate(let reason):
            return l.isZh ? "需要更新——\(reason)" : "Needs update — \(reason)"
        case .failed(let reason):
            return l.isZh ? "失败——\(reason)" : "Failed — \(reason)"
        case .notInstalled:
            return l.isZh ? "未连接" : "Not connected"
        }
    }

    // MARK: - About Tab

    private var aboutTab: some View {
        let l = store.l10n
        return VStack(spacing: 14) {
            Spacer()
            if let mark = PulseResources.brandMark() {
                Image(nsImage: mark)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
            }
            Text("Pulse")
                .font(.title2.weight(.semibold))
            Text("\(PulseVersion.displayVersion) · \(PulseVersion.distributionChannel) · \(PulseVersion.gitCommit)")
                .font(.caption.monospaced())
                .foregroundStyle(PulseVersion.distributionChannel == "stable" ? Color.secondary : Color.orange)
            Text(l.isZh ? "macOS 26 (Tahoe) · Apple Silicon 原生 Agent 交付收件箱 · 本地运行，零网络请求" : "macOS 26 (Tahoe) · Apple Silicon native Agent Inbox · 100% local, zero network")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(l.releasesLink) {
                NSWorkspace.shared.open(PulseVersion.releasesURL)
            }
            .buttonStyle(.glass)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
