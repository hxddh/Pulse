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
        let mark = signal.passed ? (isZh ? "通过" : "passed") : (isZh ? "失败" : "failed")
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
        guard sec >= 60 else { return nil }
        let mins = sec / 60
        if mins < 60 { return isZh ? "用时 \(mins)分钟" : "\(mins)m" }
        let hours = mins / 60
        let remMins = mins % 60
        if remMins == 0 { return isZh ? "用时 \(hours)小时" : "\(hours)h" }
        return isZh ? "用时 \(hours)小时\(remMins)分" : "\(hours)h \(remMins)m"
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
    package var summaryTab: String { isZh ? "总结" : "Summary" }
    package var diffTab: String { isZh ? "改动" : "Changes" }
    package var expandReview: String { isZh ? "展开审阅" : "Review" }
    package var collapseReview: String { isZh ? "收起" : "Compact" }
    package var pinPanel: String { isZh ? "置顶固定" : "Pin" }
    package var unpinPanel: String { isZh ? "取消固定" : "Unpin" }
    package var settingsMenu: String { isZh ? "Pulse 设置…" : "Pulse Settings…" }
    package var quitMenu: String { isZh ? "退出 Pulse" : "Quit Pulse" }
    package var openPulse: String { isZh ? "打开 Pulse" : "Open Pulse" }
    package var jumpOldestWait: String { isZh ? "跳到最早等待" : "Jump to Oldest Wait" }
    package var mute30m: String { isZh ? "静音 30 分钟" : "Mute for 30 Minutes" }
    package var mute1h: String { isZh ? "静音 1 小时" : "Mute for 1 Hour" }
    package var unmute: String { isZh ? "恢复通知" : "Resume Notifications" }
    package var emptyTitle: String { isZh ? "当前没有活动中的编码 Agent" : "No active coding agents" }
    package var emptySubtitle: String { isZh ? "启动 Claude Code、Codex、Cursor 或 OpenCode 后，结果会自动出现在这里。" : "Start Claude Code, Codex, Cursor, or OpenCode and results will appear here." }
    package func quietFoldLabel(_ count: Int) -> String {
        isZh ? "\(count) 个安静的" : (count == 1 ? "1 quiet" : "\(count) quiet")
    }
    package func sharedFolderNotice(_ peers: [String]) -> String {
        let joined = peers.joined(separator: "、")
        return isZh ? "与 \(joined) 在同一个文件夹里" : "Sharing folder with \(peers.joined(separator: ", "))"
    }

    // Settings
    package var tabGeneral: String { isZh ? "通用" : "General" }
    package var tabAgents: String { isZh ? "Agent" : "Agents" }
    package var tabAbout: String { isZh ? "关于" : "About" }
    package var launchAtLogin: String { isZh ? "登录时自动打开" : "Launch at Login" }
    package var globalShortcut: String { isZh ? "全局快捷键开关面板" : "Toggle Inbox with Global Shortcut" }
    package var notifyLongTurns: String { isZh ? "长任务完成或出错时通知" : "Notify when long turns finish or fail" }
    package var transcriptEnrichment: String { isZh ? "只读本地会话补全" : "Read-only local session enrichment" }
    package var transcriptEnrichmentHint: String {
        isZh
            ? "当厂商 Hook 缺少标题或静默出错时（如 Codex、启动前已打开的 Claude 会话），以只读方式补全信息。"
            : "Gracefully backfills missing titles or silent errors from local Claude/Codex JSONL files when hooks omit them."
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

    // v48 Review Craft, Undo, Filter, Live Trail, Worktree Radar & CLI
    package var undoAction: String { isZh ? "撤销" : "Undo" }
    package var undoneToast: String { isZh ? "已撤销" : "Undone" }
    package var markedSeenToast: String { isZh ? "已验收" : "Marked seen" }
    package var dismissedToast: String { isZh ? "已忽略等待" : "Dismissed wait" }
    package var restoreToInbox: String { isZh ? "放回待验收" : "Restore" }
    package func reviewedFoldLabel(_ count: Int) -> String {
        isZh ? "今日已验收 (\(count))" : "Reviewed Today (\(count))"
    }
    package var filterPlaceholder: String { isZh ? "筛选项目、分支或标题… (Esc 清除)" : "Filter project, branch, or title… (Esc)" }
    package var openInEditor: String { isZh ? "在编辑器打开" : "Open in Editor" }
    package var noRunningEditorToast: String { isZh ? "未检测到运行中的编辑器" : "No running editor detected" }
    package var prevHunkHelp: String { isZh ? "上一处改动 ([)" : "Previous hunk ([)" }
    package var nextHunkHelp: String { isZh ? "下一处改动 (])" : "Next hunk (])" }
    package var recentStepsTitle: String { isZh ? "本轮执行轨迹" : "Recent Steps" }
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
}
