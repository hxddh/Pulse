import Foundation

package enum AppLanguage: String, Sendable {
    case zh
    case en

    package static var system: AppLanguage {
        let preferred = Locale.preferredLanguages.first ?? "en"
        return preferred.lowercased().hasPrefix("zh") ? .zh : .en
    }
}

package struct L10n: Sendable {
    package let lang: AppLanguage

    package init(_ lang: AppLanguage = .system) {
        self.lang = lang
    }

    package var isZh: Bool { lang == .zh }

    // MARK: - Header & Status

    package func headerTitle(waiting: Int, ready: Int, failed: Int, working: Int) -> String {
        if waiting > 0 {
            return isZh ? "\(waiting) 个需要你" : (waiting == 1 ? "1 needs you" : "\(waiting) need you")
        }
        if ready > 0 {
            if failed > 0 && failed == ready {
                return isZh ? "\(failed) 个出错了" : (failed == 1 ? "1 failed" : "\(failed) failed")
            }
            return isZh ? "\(ready) 个待验收" : (ready == 1 ? "1 ready to review" : "\(ready) ready to review")
        }
        if working > 0 {
            return isZh ? "\(working) 个运行中" : (working == 1 ? "1 running" : "\(working) running")
        }
        return "Pulse"
    }

    package func headerSubtitle(waiting: Int, ready: Int, working: Int) -> String? {
        var parts: [String] = []
        if waiting > 0 && ready > 0 {
            parts.append(isZh ? "\(ready) 个待验收" : "\(ready) ready")
        }
        if (waiting > 0 || ready > 0) && working > 0 {
            parts.append(isZh ? "\(working) 个在跑" : "\(working) running")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    package func lampSentence(for lamp: LampState, quietRemaining: String? = nil) -> String {
        let base: String = switch lamp {
        case .needsYou(let count, _):
            isZh ? "\(count) 个 Agent 需要你" : (count == 1 ? "1 agent needs you" : "\(count) agents need you")
        case .ready(let count, let hasFailure):
            if hasFailure {
                isZh ? "\(count) 个结果待验收（含出错）" : "\(count) ready to review (includes failure)"
            } else {
                isZh ? "\(count) 个结果待验收" : (count == 1 ? "1 result ready to review" : "\(count) results ready to review")
            }
        case .active(let count):
            isZh ? "\(count) 个 Agent 运行中" : (count == 1 ? "1 agent running" : "\(count) agents running")
        case .quiet:
            isZh ? "没有活动中的编码 Agent" : "No active coding agents"
        }
        if let quietRemaining {
            return isZh ? "\(base) · 已静音 \(quietRemaining)" : "\(base) · Muted \(quietRemaining)"
        }
        return base
    }

    // MARK: - Wait & Outcome Phrases

    package func waitLabel(_ kind: WaitKind) -> String {
        switch kind {
        case .permission: isZh ? "请求权限" : "Asked permission"
        case .question: isZh ? "在问你" : "Asked a question"
        case .input: isZh ? "等待输入" : "Waiting for input"
        }
    }

    package func statusBadge(_ status: SessionStatus) -> String {
        switch status {
        case .waiting(let w): waitLabel(w.kind)
        case .ready(let o): o.failed ? (isZh ? "出错了" : "Failed") : (isZh ? "做完了" : "Ready")
        case .working: isZh ? "运行中" : "Running"
        case .idle(.atPrompt): isZh ? "停在提示符" : "At prompt"
        case .idle(.dismissed): isZh ? "已忽略等待" : "Dismissed wait"
        case .idle(.discovered): isZh ? "已发现" : "Discovered"
        }
    }

    package func commitLabel(_ state: CommitState, count: Int) -> String? {
        switch state {
        case .committed:
            return isZh ? (count > 1 ? "已提交 (\(count))" : "已提交") : (count > 1 ? "Committed (\(count))" : "Committed")
        case .uncommitted:
            return isZh ? "未提交" : "Uncommitted"
        case .mixed:
            return isZh ? "部分未提交" : "Partially uncommitted"
        case .none:
            return nil
        }
    }

    package func diffSummaryText(_ diff: DiffSummary) -> String {
        if !diff.hasChanges {
            return isZh ? "没有文件改动" : "No file changes"
        }
        var parts: [String] = []
        parts.append(isZh ? "改了 \(diff.fileCount) 个文件" : (diff.fileCount == 1 ? "1 file" : "\(diff.fileCount) files"))
        if diff.additions > 0 || diff.deletions > 0 {
            parts.append("+\(diff.additions) −\(diff.deletions)")
        }
        if let commit = commitLabel(diff.commitState, count: diff.commitCount) {
            parts.append(commit)
        }
        return parts.joined(separator: " · ")
    }

    package func verificationLabel(_ signal: VerificationSignal) -> String {
        let mark: String = switch signal.status {
        case .passed: isZh ? "通过" : "passed"
        case .failed: isZh ? "失败" : "failed"
        case .ran: isZh ? "已运行" : "ran"
        }
        return "\(signal.command) · \(mark)"
    }

    // MARK: - Relative Time & Duration

    package func relativeTime(sinceMs: Int64, nowMs: Int64) -> String {
        let diffSec = max(0, (nowMs - sinceMs) / 1000)
        if diffSec < 60 { return isZh ? "刚刚" : "now" }
        let mins = diffSec / 60
        if mins < 60 { return isZh ? "\(mins)分钟" : "\(mins)m" }
        let hours = mins / 60
        if hours < 24 { return isZh ? "\(hours)小时" : "\(hours)h" }
        let days = hours / 24
        return isZh ? "\(days)天" : "\(days)d"
    }

    package func durationText(ms: Int64) -> String? {
        let sec = ms / 1000
        guard sec >= 1 else { return nil }
        if sec < 60 { return isZh ? "\(sec)秒" : "\(sec)s" }
        let mins = sec / 60
        let remSec = sec % 60
        if mins < 60 {
            if remSec == 0 { return isZh ? "\(mins)分钟" : "\(mins)m" }
            return isZh ? "\(mins)分\(remSec)秒" : "\(mins)m \(remSec)s"
        }
        let hours = mins / 60
        let remMins = mins % 60
        if remMins == 0 { return isZh ? "\(hours)小时" : "\(hours)h" }
        return isZh ? "\(hours)小时\(remMins)分" : "\(hours)h \(remMins)m"
    }

    package func localizedCaveat(_ raw: String) -> String {
        guard isZh else { return raw }
        switch raw {
        case "installed — nothing heard yet":
            return "已安装，尚未收到事件"
        case "installed — approve in Codex /hooks if quiet":
            return "已安装——如无响应请在 Codex 内运行 /hooks 信任"
        case "hooks disabled", "hooks disabled (disableAllHooks)":
            return "Hook 已被用户配置禁用"
        case "blocked by managed policy":
            return "被组织策略拦截"
        default:
            if raw.hasPrefix("shadowed by ") {
                return "被 \(raw.dropFirst("shadowed by ".count)) 覆盖"
            }
            return raw
        }
    }

    // MARK: - Actions & Labels

    package var goToTerminal: String { isZh ? "去终端" : "Go to Terminal" }
    package var openApp: String { isZh ? "打开应用" : "Open App" }
    package var copyAttach: String { isZh ? "复制接入命令" : "Copy Attach Command" }
    package var markSeen: String { isZh ? "验收" : "Mark Seen" }
    package var markAllSeen: String { isZh ? "全部验收" : "Mark All Seen" }
    package var dismissWait: String { isZh ? "忽略" : "Dismiss" }
    package var copyText: String { isZh ? "复制" : "Copy" }
    package var copiedToast: String { isZh ? "已复制到剪贴板" : "Copied to clipboard" }
    package var copiedAttachToast: String { isZh ? "已复制接入命令，粘贴到任意终端即可接入" : "Copied attach command — paste into any terminal" }
    package var summaryTab: String { isZh ? "简报" : "Brief" }
    package var diffTab: String { isZh ? "代码改动" : "Changes" }
    package var terminalTab: String { isZh ? "实时终端" : "Live Terminal" }
    package var expandReview: String { isZh ? "打开工作台" : "Workbench" }
    package var collapseReview: String { isZh ? "收起" : "Compact" }
    package var pinPanel: String { isZh ? "置顶固定" : "Pin" }
    package var unpinPanel: String { isZh ? "取消固定" : "Unpin" }
    package var settingsMenu: String { isZh ? "Pulse 设置…" : "Pulse Settings…" }
    package var quitMenu: String { isZh ? "退出 Pulse" : "Quit Pulse" }
    package var openPulse: String { isZh ? "打开快速弹窗" : "Open Quick Popover" }
    package var openWorkbench: String { isZh ? "打开指挥台窗口" : "Open Workbench Window" }
    package var jumpOldestWait: String { isZh ? "跳到最早等待" : "Jump to Oldest Wait" }
    package var mute30m: String { isZh ? "静音 30 分钟" : "Mute for 30 Minutes" }
    package var mute1h: String { isZh ? "静音 1 小时" : "Mute for 1 Hour" }
    package var unmute: String { isZh ? "恢复通知" : "Resume Notifications" }
    package var emptyTitle: String { isZh ? "当前没有活动中的编码 Agent" : "No active coding agents" }
    package var emptySubtitle: String { isZh ? "启动 Claude Code、Codex、Cursor 或 OpenCode 后，会话会实时出现在这里。" : "Start Claude Code, Codex, Cursor, or OpenCode and live sessions will appear here." }
    package func quietFoldLabel(_ count: Int) -> String {
        isZh ? "安静会话 (\(count))" : "Quiet (\(count))"
    }
    package func sharedFolderNotice(_ peers: [String]) -> String {
        let joined = peers.joined(separator: "、")
        return isZh ? "与 \(joined) 共享同一目录" : "Sharing folder with \(peers.joined(separator: ", "))"
    }

    // Settings
    package var tabGeneral: String { isZh ? "通用" : "General" }
    package var tabAgents: String { isZh ? "Agent" : "Agents" }
    package var tabAbout: String { isZh ? "关于" : "About" }
    package var launchAtLogin: String { isZh ? "登录时自动打开" : "Launch at Login" }
    package var globalShortcut: String { isZh ? "全局快捷键开关面板" : "Toggle Pulse with Global Shortcut" }
    package var notifyLongTurns: String { isZh ? "长任务完成或出错时通知" : "Notify when turns finish or fail" }
    package var transcriptEnrichment: String { isZh ? "只读本地会话补全与上下文监测" : "Read-only transcript enrichment & context %" }
    package var transcriptEnrichmentHint: String {
        isZh
            ? "以只读方式解析 Claude/Codex 本地 JSONL，补全标题、静默报错、模型名与上下文窗口占用百分比。"
            : "Reads local Claude/Codex JSONL files (read-only) to backfill titles, silent errors, model name, and context usage %."
    }
    package var connectAll: String { isZh ? "全部连接" : "Connect All" }
    package var disconnectAll: String { isZh ? "全部断开" : "Disconnect All" }
    package var testConnection: String { isZh ? "测试连接" : "Test Connection" }
    package var copyReport: String { isZh ? "复制诊断报告" : "Copy Diagnostics Report" }
    package var diagnosticsSection: String { isZh ? "诊断" : "Diagnostics" }
    package var releasesLink: String { isZh ? "版本发布…" : "Releases…" }
    package var tier1Title: String { isZh ? "主力适配（Tier 1）" : "First-Class (Tier 1)" }
    package var tier2Title: String { isZh ? "声明式扩展（Tier 2）" : "Declarative Profiles (Tier 2)" }
    package var noWaitsSupported: String { isZh ? "不报告等待" : "Doesn't report waits" }

    // v48 & v49 Cockpit Actions
    package var undoAction: String { isZh ? "撤销" : "Undo" }
    package var undoneToast: String { isZh ? "已撤销" : "Undone" }
    package var markedSeenToast: String { isZh ? "已验收" : "Marked seen" }
    package var dismissedToast: String { isZh ? "已忽略等待" : "Dismissed wait" }
    package var restoreToInbox: String { isZh ? "放回待验收" : "Restore" }
    package func reviewedFoldLabel(_ count: Int) -> String {
        isZh ? "已验收历史 (\(count))" : "Reviewed History (\(count))"
    }
    package var filterPlaceholder: String { isZh ? "搜索会话、项目、分支或历史… (Esc)" : "Search sessions, projects, branches, history… (Esc)" }
    package var openInEditor: String { isZh ? "在编辑器打开" : "Open in Editor" }
    package var noRunningEditorToast: String { isZh ? "未检测到运行中的编辑器" : "No running editor detected" }
    package var prevHunkHelp: String { isZh ? "上一处改动 ([)" : "Previous hunk ([)" }
    package var nextHunkHelp: String { isZh ? "下一处改动 (])" : "Next hunk (])" }
    package var recentStepsTitle: String { isZh ? "本轮执行轨迹" : "Execution Timeline" }
    package func worktreeCollisionNotice(_ collision: WorktreeCollision) -> String {
        let branchText = collision.branch.map { " (\($0))" } ?? ""
        let previewFiles = collision.files.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        let more = collision.files.count > 3 ? (isZh ? " 等 \(collision.files.count) 个文件" : " +\(collision.files.count - 3) more") : ""
        return isZh
            ? "跨 Worktree 撞车：\(collision.agent)\(branchText) 也修改了 \(previewFiles)\(more)"
            : "Worktree overlap: \(collision.agent)\(branchText) also modified \(previewFiles)\(more)"
    }
    package var cliSectionTitle: String { isZh ? "命令行伙伴 (pulse)" : "Command Line (pulse)" }
    package var cliInstallButton: String { isZh ? "安装 ~/.local/bin/pulse" : "Install ~/.local/bin/pulse" }
    package var cliRemoveButton: String { isZh ? "移除软链" : "Remove Symlink" }
    package var cliHint: String {
        isZh
            ? "支持 `pulse status [--json | --tmux]`、`pulse doctor` 与 `pulse diff`，便于集成到 tmux / SketchyBar / Raycast。"
            : "Provides `pulse status [--json | --tmux]`, `pulse doctor`, and `pulse diff` for tmux, SketchyBar, and Raycast."
    }

    // v49 Actionable Cockpit Copy
    package var approveAction: String { isZh ? "批准" : "Approve" }
    package var denyAction: String { isZh ? "拒绝" : "Deny" }
    package var interruptAction: String { isZh ? "中止 Ctrl-C" : "Stop Ctrl-C" }
    package var sendFollowUpPlaceholder: String { isZh ? "向该会话发送追问… (⌘↩)" : "Send follow-up to session… (⌘↩)" }
    package var queueNextPlaceholder: String { isZh ? "排队下一条指令（本轮结束后自动发送）… (⌘↩)" : "Queue next prompt (auto-sent when turn finishes)… (⌘↩)" }
    package var sendAction: String { isZh ? "发送" : "Send" }
    package var queueAction: String { isZh ? "入队" : "Queue" }
    package var stageFileAction: String { isZh ? "暂存" : "Stage" }
    package var revertFileAction: String { isZh ? "安全回滚" : "Safe Revert" }
    package var refreshDiffAction: String { isZh ? "刷新改动" : "Refresh Diff" }
    package var spawnWorktreeAction: String { isZh ? "派生 Worktree" : "Spawn Worktree" }
    package var archiveSessionAction: String { isZh ? "归档隐藏" : "Archive" }
    package var groupByProjectLabel: String { isZh ? "按项目分组" : "Group by Project" }
    package var historySearchLabel: String { isZh ? "14 天历史检索" : "14-Day History Search" }
    package var currentPromptTitle: String { isZh ? "本轮指令" : "Turn Prompt" }
    package var commitsTitle: String { isZh ? "本轮提交" : "Commits" }
}
