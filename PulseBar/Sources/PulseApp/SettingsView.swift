import AppKit
import Observation
import PulseKit
import SwiftUI

/// Resizable native macOS 26 Settings window (General · Cockpit · Agents · About) with live tab switching,
/// Custom Shortcut Recorder, opt-in Cockpit controls, and live relative timestamps.
@MainActor
package final class SettingsWindowController: NSObject, NSWindowDelegate {
    package static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let navState = SettingsNavState()

    package var isOpen: Bool {
        window?.isVisible ?? false
    }

    package func show(store: AppStore, tab: Int? = nil) {
        if let tab { navState.selectedTab = tab }
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let root = SettingsRootView(store: store, navState: navState)
        let hosting = NSHostingController(rootView: root)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 580),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = store.l10n.isZh ? "Pulse 设置" : "Pulse Settings"
        win.minSize = NSSize(width: 540, height: 500)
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

@MainActor
@Observable
private final class SettingsNavState {
    var selectedTab: Int = 0
}

private struct SettingsRootView: View {
    @Bindable var store: AppStore
    @Bindable var navState: SettingsNavState
    @State private var diagnosticsExpanded = false
    @State private var copiedDiagnostics = false

    var body: some View {
        let l = store.l10n
        TabView(selection: $navState.selectedTab) {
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
        .frame(minWidth: 540, minHeight: 500)
    }

    // MARK: - General & Actionable Cockpit Tab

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
                    Picker(l.isZh ? "预设快捷键" : "Preset Shortcut", selection: Binding(
                        get: { store.settings.shortcut },
                        set: { preset in
                            store.updateSetting {
                                $0.shortcut = preset
                                $0.customShortcut = nil
                            }
                        }
                    )) {
                        ForEach(ShortcutPreset.allCases, id: \.self) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }

                    ShortcutRecorderRow(
                        customShortcut: store.settings.customShortcut,
                        l10n: l,
                        onRecord: { recorded in
                            store.updateSetting { $0.customShortcut = recorded }
                        },
                        onClear: {
                            store.updateSetting { $0.customShortcut = nil }
                        }
                    )

                    if store.shortcutConflict {
                        Text(l.isZh ? "该快捷键已被其他应用占用，请更换组合。" : "Shortcut is already in use by another app.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section(l.isZh ? "通知与提示音" : "Notifications & Sounds") {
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

                if store.settings.notifyLongTurns {
                    Picker(l.isZh ? "长任务通知阈值" : "Long-turn threshold", selection: Binding(
                        get: { store.settings.longTurnThresholdSec },
                        set: { sec in store.updateSetting { $0.longTurnThresholdSec = sec } }
                    )) {
                        Text(l.isZh ? "所有完成 (0 秒)" : "Every turn (0s)").tag(0)
                        Text(l.isZh ? "30 秒" : "30 seconds").tag(30)
                        Text(l.isZh ? "1 分钟" : "1 minute").tag(60)
                        Text(l.isZh ? "2 分钟" : "2 minutes").tag(120)
                        Text(l.isZh ? "5 分钟" : "5 minutes").tag(300)
                    }
                }

                Toggle(l.isZh ? "等待权限/输入时播放提示音" : "Play sound on wait alerts", isOn: Binding(
                    get: { store.settings.notifySound },
                    set: { v in store.updateSetting { $0.notifySound = v } }
                ))

                Toggle(l.isZh ? "任务出错时播放提示音" : "Play sound when a turn fails", isOn: Binding(
                    get: { store.settings.notifyFailureSound },
                    set: { v in store.updateSetting { $0.notifyFailureSound = v } }
                ))
            }

            Section(l.isZh ? "指挥台主动控制（按需开启）" : "Actionable Cockpit Controls (Opt-In)") {
                Toggle(l.isZh ? "Claude Code 同步权限审批（支持弹窗/通知直接批准）" : "Interactive Approval for Claude Code (Approve/Deny in Pulse)", isOn: Binding(
                    get: { store.settings.interactiveApproval },
                    set: { v in store.updateSetting { $0.interactiveApproval = v } }
                ))
                if store.settings.interactiveApproval {
                    Picker(l.isZh ? "审批超时回落终端" : "Approval fallback timeout", selection: Binding(
                        get: { store.settings.approvalTimeoutSec },
                        set: { sec in store.updateSetting { $0.approvalTimeoutSec = sec } }
                    )) {
                        Text("30s").tag(30)
                        Text("45s").tag(45)
                        Text("60s").tag(60)
                        Text("90s").tag(90)
                    }
                    Text(l.isZh
                        ? "开启后请前往「Agent」标签点击更新 Claude Code Hook。超时未操作时自动交还终端确认，永不误批或卡死。"
                        : "Update Claude Code hooks in the Agents tab after toggling. Unanswered requests safely fall back to your terminal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle(l.isZh ? "终端控制桥（实时输出、追问、排队下一条与 Ctrl-C）" : "Terminal Control Bridge (Live Peek, Follow-Up, Queue & Ctrl-C)", isOn: Binding(
                    get: { store.settings.terminalControlEnabled },
                    set: { v in store.updateSetting { $0.terminalControlEnabled = v } }
                ))

                Toggle(l.isZh ? "Diff 面板允许暂存与安全回滚" : "Enable Stage & Safe Revert in Diff Viewer", isOn: Binding(
                    get: { store.settings.gitWriteActionsEnabled },
                    set: { v in store.updateSetting { $0.gitWriteActionsEnabled = v } }
                ))
                Text(l.isZh
                    ? "安全回滚会先通过 `git stash create`（或临时目录备份）保存当前修改后再还原文件。"
                    : "Safe Revert creates a dangling `git stash create` backup ref (or temp backup for untracked files) before restoring.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker(l.isZh ? "首选打开文件的编辑器（仅限运行中）" : "Preferred running editor for diff files", selection: Binding(
                    get: { store.settings.preferredEditorBundle },
                    set: { val in store.updateSetting { $0.preferredEditorBundle = val } }
                )) {
                    Text(l.isZh ? "自动（优先宿主编辑器）" : "Auto (host editor first)").tag("")
                    Text("Cursor").tag("com.todesktop.230313mzl4w4u92")
                    Text("VS Code").tag("com.microsoft.VSCode")
                    Text("Windsurf").tag("com.exafunction.windsurf")
                    Text("Zed").tag("dev.zed.Zed")
                    Text("Xcode").tag("com.apple.dt.Xcode")
                    Text("Sublime Text").tag("com.sublimetext.4")
                }
            }

            Section(l.isZh ? "本地会话补全与窗口定位" : "Enrichment & Window Focus") {
                Toggle(l.transcriptEnrichment, isOn: Binding(
                    get: { store.settings.transcriptEnrichment },
                    set: { v in store.updateSetting { $0.transcriptEnrichment = v } }
                ))
                Text(l.transcriptEnrichmentHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    let trusted = TerminalFocus.isAccessibilityTrusted()
                    Label(
                        trusted
                            ? (l.isZh ? "辅助功能已授权（支持按目录精准切窗）" : "Accessibility granted (exact window matching)")
                            : (l.isZh ? "未授权辅助功能（仅按应用激活 Ghostty/VS Code/Cursor）" : "Accessibility not granted (app-level focus for Ghostty/VS Code)"),
                        systemImage: trusted ? "checkmark.shield.fill" : "exclamationmark.shield"
                    )
                    .font(.caption)
                    .foregroundStyle(trusted ? Color.green : Color.secondary)
                    Spacer()
                    if !trusted {
                        Button(l.isZh ? "去授权" : "Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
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
                if case .installed = store.cliSymlinkState, !isLocalBinInPath {
                    Text(l.isZh
                        ? "提示：`~/.local/bin` 尚未加入 `$PATH`，可在 `~/.zshrc` 中添加 `export PATH=\"$HOME/.local/bin:$PATH\"`。"
                        : "Note: `~/.local/bin` is not in `$PATH`. Add `export PATH=\"$HOME/.local/bin:$PATH\"` to `~/.zshrc`.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(l.cliHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var isLocalBinInPath: Bool {
        let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return pathEnv.split(separator: ":").contains { String($0) == localBin || String($0) == "~/.local/bin" }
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
                                Button(copiedDiagnostics ? (l.isZh ? "已复制 ✓" : "Copied ✓") : l.copyReport) {
                                    store.copyDiagnosticsReport()
                                    copiedDiagnostics = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(2))
                                        copiedDiagnostics = false
                                    }
                                }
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
        let isOn = conn.state == .installed || conn.state.isNeedsUpdate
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
            if let caveat = conn.caveat { return l.localizedCaveat(caveat) }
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
            Text(l.isZh ? "macOS 26 (Tahoe) · Apple Silicon 原生 Agent 指挥台 · 本地运行，零网络请求" : "macOS 26 (Tahoe) · Apple Silicon native Agent Cockpit · 100% local, zero network")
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

// MARK: - Live Custom Keyboard Shortcut Recorder

private struct ShortcutRecorderRow: View {
    let customShortcut: CustomShortcut?
    let l10n: L10n
    let onRecord: (CustomShortcut) -> Void
    let onClear: () -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Text(l10n.isZh ? "自定义快捷键" : "Custom Shortcut")
            Spacer()
            if isRecording {
                Text(l10n.isZh ? "请按下组合键… (Esc 取消)" : "Press shortcut… (Esc to cancel)")
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                Button(l10n.isZh ? "取消" : "Cancel") { stopRecording() }
                    .controlSize(.small)
            } else {
                if let custom = customShortcut {
                    Text(custom.displayLabel)
                        .font(.callout.monospaced())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    Button(l10n.isZh ? "清除" : "Clear") { onClear() }
                        .controlSize(.small)
                }
                Button(l10n.isZh ? "录制快捷键" : "Record Shortcut") { startRecording() }
                    .controlSize(.small)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc cancels
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !flags.isEmpty else { return nil } // Require at least one modifier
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
