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
            if diff.incomplete { return isZh ? "改动没有测全" : "Changes not fully measured" }
            return isZh ? "没有文件改动" : "No file changes"
        }
        var parts: [String] = []
        parts.append(isZh ? "改了 \(diff.fileCount) 个文件" : (diff.fileCount == 1 ? "1 file" : "\(diff.fileCount) files"))
        if diff.additions > 0 || diff.deletions > 0 {
            parts.append(lineCounts(added: diff.additions, removed: diff.deletions))
        }
        if let commit = commitLabel(diff.commitState, count: diff.commitCount) {
            parts.append(commit)
        }
        if let doubt = diffDoubt(diff) { parts.append(doubt) }
        return parts.joined(separator: " · ")
    }

    /// What is not sure about the numbers, in a few words; nil when nothing is.
    package func diffDoubt(_ diff: DiffSummary) -> String? {
        if diff.incomplete { return isZh ? (diff.hasChanges ? "可能不全" : "改动没有测全") : (diff.hasChanges ? "may be incomplete" : "Changes not fully measured") }
        return diff.mayHoldEarlier ? (isZh ? "可能含之前的改动" : "may include earlier edits") : nil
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
        guard isZh else {
            return raw == "installed — approve in Codex /hooks if quiet" ? "Nothing heard yet. Run /hooks in Codex once and trust Pulse" : raw
        }
        switch raw {
        case "installed — nothing heard yet":
            return "已安装，尚未收到事件"
        case "installed — approve in Codex /hooks if quiet":
            return "已装好，还没收到消息。在 Codex 里运行一次 /hooks，信任 Pulse"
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
    package var goToTerminalHelp: String { isZh ? "去终端（↩）" : "Go to Terminal (↩)" }
    package var markSeenHelp: String { isZh ? "验收（⌘D）" : "Mark Seen (⌘D)" }
    package var dismissHelp: String { isZh ? "忽略（⌘D）" : "Dismiss (⌘D)" }
    package var moreMenu: String { isZh ? "更多" : "More" }
    package var copyAttach: String { isZh ? "复制接入命令" : "Copy Attach Command" }
    package var markSeen: String { isZh ? "验收" : "Mark Seen" }
    package var markAllSeen: String { isZh ? "全部验收" : "Mark All Seen" }
    package var dismissWait: String { isZh ? "忽略" : "Dismiss" }
    package var copyText: String { isZh ? "复制" : "Copy" }
    package var copiedToast: String { isZh ? "已复制" : "Copied" }
    package var copiedAttachToast: String { isZh ? "已复制接入命令，粘贴到任意终端即可接入" : "Copied attach command — paste into any terminal" }
    package var summaryTab: String { isZh ? "简报" : "Brief" }
    package var diffTab: String { isZh ? "改动" : "Changes" }
    package var pinPanel: String { isZh ? "保持在最前" : "Keep on Top" }
    package var settingsMenu: String { isZh ? "Pulse 设置…" : "Pulse Settings…" }
    package var quitMenu: String { isZh ? "退出 Pulse" : "Quit Pulse" }
    package var openPulse: String { isZh ? "打开 Pulse" : "Open Pulse" }
    package var openWorkbench: String { isZh ? "打开审阅窗口" : "Open Review Window" }
    package var jumpOldestWait: String { isZh ? "去等得最久的终端" : "Go to the Oldest Wait" }
    package var mute30m: String { isZh ? "静音 30 分钟" : "Mute for 30 Minutes" }
    package var mute1h: String { isZh ? "静音 1 小时" : "Mute for 1 Hour" }
    package var unmute: String { isZh ? "恢复通知" : "Resume Notifications" }
    package var emptyTitle: String { isZh ? "现在没有 Agent 在工作" : "No agents at work" }
    package var emptySubtitle: String { isZh ? "启动 Claude Code、Codex、Cursor 或 OpenCode，它们做的事会出现在这里。" : "Start Claude Code, Codex, Cursor or OpenCode, and what they do appears here." }
    package func quietFoldLabel(_ count: Int) -> String {
        isZh ? "空闲 \(count)" : "Idle \(count)"
    }
    package func sharedFolderNotice(_ peers: [String]) -> String {
        let joined = peers.joined(separator: "、")
        return isZh ? "\(joined) 也在这个目录里工作" : "Same folder as \(peers.joined(separator: ", "))"
    }

    // Settings
    package var tabGeneral: String { isZh ? "通用" : "General" }
    package var tabAgents: String { isZh ? "Agent" : "Agents" }
    package var tabAbout: String { isZh ? "关于" : "About" }
    package var launchAtLogin: String { isZh ? "登录时自动打开" : "Launch at Login" }
    package var globalShortcut: String { isZh ? "用快捷键打开 Pulse" : "Open Pulse with a Shortcut" }
    package var transcriptEnrichment: String { isZh ? "读取本机的会话记录" : "Read Transcripts on This Mac" }
    package var transcriptEnrichmentHint: String {
        isZh
            ? "用 Claude、Codex 和 Copilot 存在本机的记录，补上标题、最后的回复、测试的结果和没报出来的错误。只读，不联网。"
            : "Claude, Codex and Copilot keep records here: titles, last replies, how tests ended, and errors they did not report. Read only, no network."
    }
    package var connectAll: String { isZh ? "全部连接" : "Connect All" }
    package var disconnectAll: String { isZh ? "全部断开" : "Disconnect All" }
    package var testConnection: String { isZh ? "测试" : "Test" }
    package var releasesLink: String { isZh ? "版本发布…" : "Releases…" }

    // Results & history
    package var undoAction: String { isZh ? "撤销" : "Undo" }
    package var undoneToast: String { isZh ? "已撤销" : "Undone" }
    package var markedSeenToast: String { isZh ? "已验收" : "Marked seen" }
    package var dismissedToast: String { isZh ? "已忽略等待" : "Dismissed wait" }
    package var sessionMovedOnToast: String {
        isZh ? "会话已有新进展，旧结果仍在历史里" : "The session has moved on — the old result stays in history"
    }
    package var restoreToInbox: String { isZh ? "放回待验收" : "Restore" }
    package var filterPlaceholder: String { isZh ? "搜索会话和历史" : "Search Sessions and History" }
    package var openInEditor: String { isZh ? "在编辑器打开" : "Open in Editor" }
    package var noRunningEditorToast: String { isZh ? "没有打开着的编辑器；Pulse 不会替你启动" : "No editor is open — Pulse does not start one" }
    package var prevHunkHelp: String { isZh ? "上一处改动（[）" : "Previous Change ([)" }
    package var nextHunkHelp: String { isZh ? "下一处改动（]）" : "Next Change (])" }
    package func worktreeCollisionNotice(_ collision: WorktreeCollision) -> String {
        let branchText = collision.branch.map { " (\($0))" } ?? ""
        let previewFiles = collision.files.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        let more = collision.files.count > 3 ? (isZh ? " 等 \(collision.files.count) 个文件" : " +\(collision.files.count - 3) more") : ""
        return isZh
            ? "\(collision.agent)\(branchText) 在另一个工作目录里也改了 \(previewFiles)\(more)"
            : "In another worktree, \(collision.agent)\(branchText) also changed \(previewFiles)\(more)"
    }
    package var cliSectionTitle: String { isZh ? "命令行里的 pulse" : "pulse on the Command Line" }
    package var cliInstallButton: String { isZh ? "安装" : "Install" }
    package var cliRemoveButton: String { isZh ? "移除" : "Remove" }
    package var cliHint: String {
        isZh ? "在终端、tmux 或 SketchyBar 里看状态和改动。" : "Status and changes in a terminal, tmux or SketchyBar."
    }
    package var cliInstalledHint: String {
        isZh ? "装在 ~/.local/bin。如果终端说找不到 pulse，把这个目录加进 PATH。" : "In ~/.local/bin. If your shell cannot find pulse, add that folder to PATH."
    }
    package var cliConflict: String {
        isZh ? "~/.local/bin/pulse 已经是别的文件，没有动它。" : "~/.local/bin/pulse is another file already; it was left alone."
    }

    package var archiveSessionAction: String { isZh ? "收起这个会话" : "Put Away" }
    package var groupByProjectLabel: String { isZh ? "按项目分组" : "Group by Project" }
    package var currentPromptTitle: String { isZh ? "你的要求" : "You Asked" }

    // What a turn changed
    package func sharedChangesNotice(_ peers: [String]) -> String {
        isZh
            ? "\(peers.joined(separator: "、")) 同时在这个目录工作，下面可能有它的改动"
            : "\(peers.joined(separator: ", ")) worked in this folder too — some changes may be theirs"
    }
    package var lateChangesNotice: String {
        isZh ? "这份改动是后来读取的，可能包含这一轮之后的修改" : "Read after the turn ended — it may include later changes"
    }
    package var truncatedChangesNotice: String {
        isZh ? "改动太多，只显示了前面一部分" : "Too much to show in full — only the first part is here"
    }
    package var incompleteChangesNotice: String {
        isZh
            ? "改动可能不全：子模块、别的仓库或工作目录、暂存起来的（stash）、手工解决的冲突，或丢掉的改动，这些没有算全"
            : "May not be everything: work in a submodule, another repository or worktree, a stash, a conflict resolved by hand, or discarded edits is not all counted"
    }
    package var changesTextNotKept: String {
        isZh ? "这一轮太久了，代码内容已经不再保留" : "This turn is too old: the text of its changes is no longer kept"
    }
    package var earlierEdits: String { isZh ? "含这一轮之前的改动" : "Includes edits from before this turn" }
    package var earlierEditsNotice: String {
        isZh ? "带时钟标记的文件在这一轮之前就改过，显示的包含之前的改动" : "Files with a clock were already edited before this turn, and that is shown too"
    }
    package var startNotSeenNotice: String {
        isZh ? "没看到这一轮开始时的样子，没提交的文件里可能有之前的改动" : "How the folder was as this turn began was not seen — files not committed may hold earlier edits"
    }
    package func changesElsewhereNotice(_ folder: String) -> String {
        isZh ? "这些改动在 \(folder)" : "These changes are in \(folder)"
    }
    package var codexTrustHint: String {
        isZh ? "连接后，在 Codex 里运行一次 /hooks，信任 Pulse；不然收不到它的消息。" : "Once connected, run /hooks in Codex and trust Pulse, or nothing is heard from it."
    }
    package var updatesHint: String { isZh ? "Pulse 不联网，有新版本也不会提醒。" : "Pulse uses no network, so it cannot tell you of a new version." }
    package func recoveredData(_ file: String) -> String {
        isZh ? "Pulse 的记录文件坏了，已重新开始；旧文件留作 \(file)" : "Pulse’s records were damaged, so it started over; the old file was kept as \(file)"
    }
    package var readingChanges: String { isZh ? "正在读取改动…" : "Reading changes…" }
    package var noChanges: String { isZh ? "这一轮没有改动文件" : "This turn changed no files" }
    package var turnStillRunning: String { isZh ? "这一轮还没结束，结束后会显示改动" : "Changes appear when this turn ends" }
    package var nothingToReview: String {
        isZh ? "没有待验收的结果；看过的在历史里" : "No result to review — reviewed ones are in history"
    }
    package var changesNotRecorded: String { isZh ? "这一轮的代码改动没有记录" : "No changes were recorded for this turn" }
    package var changesStartUnknown: String {
        isZh ? "没有看到这一轮是什么时候开始的，分不清哪些是它改的" : "Pulse did not see this turn start, so it cannot tell which changes are its own"
    }
    package var changesUnreadable: String {
        isZh ? "这里不是 Git 仓库，或者没能完整读取" : "Not a Git repository, or it could not be read in full"
    }
    package var readChangesNow: String { isZh ? "现在读取" : "Read Now" }
    package var readChangesNowHint: String {
        isZh ? "可能会包含这一轮之后的修改。" : "This may include changes made after the turn."
    }
    package var commitsTitle: String { isZh ? "提交" : "Commits" }

    // Lists
    package func lineCounts(added: Int, removed: Int) -> String {
        [added > 0 ? "+\(added)" : nil, removed > 0 ? "−\(removed)" : nil].compactMap(\.self).joined(separator: " ")
    }
    package var historyTitle: String { isZh ? "看过的" : "Seen" }
    package var noMatches: String { isZh ? "没有找到" : "No matches" }
    package var searchHelp: String { isZh ? "搜索（/）" : "Search (/)" }
    package var expanded: String { isZh ? "已展开" : "Expanded" }
    package var collapsed: String { isZh ? "已收起" : "Collapsed" }
    package var setupTitle: String { isZh ? "找到这些 Agent，要连接吗？" : "Connect the agents on this Mac?" }
    package var notNow: String { isZh ? "以后再说" : "Not Now" }

    // One turn
    package var pageLabel: String { isZh ? "页面" : "Page" }
    package var copied: String { isZh ? "已复制" : "Copied" }
    package var answerInTerminal: String { isZh ? "在它的终端里回答。" : "Answer it in its terminal." }
    package var noSummary: String { isZh ? "这一轮结束了，没有留下文字。" : "The turn ended without a message." }
    package var idleNote: String { isZh ? "停在提示符，没有在工作。" : "At its prompt, not working." }
    package func running(_ tool: String?) -> String {
        guard let tool, !tool.isEmpty else { return isZh ? "正在工作" : "Working" }
        return isZh ? "正在用 \(tool)" : "Using \(tool)"
    }
    package func failedCheckTitle(_ command: String) -> String { isZh ? "\(command) 没有通过" : "\(command) failed" }
    package func moreFiles(_ count: Int) -> String { isZh ? "还有 \(count) 个文件" : "\(count) more" }
    package func allFiles(_ count: Int) -> String { isZh ? "全部 \(count) 个文件" : "All \(count) Files" }
    package func fileState(_ file: DiffFile) -> String {
        if file.isDeleted { return isZh ? "已删除" : "Deleted" }
        if file.isUntracked { return isZh ? "新文件" : "New" }
        return isZh ? "改过" : "Changed"
    }
    package func stepsTitle(_ count: Int, failed: Int) -> String {
        let steps = isZh ? "步骤 \(count)" : "Steps \(count)"
        return failed == 0 ? steps : steps + (isZh ? "，\(failed) 步出错" : ", \(failed) failed")
    }
    package var stepFailed: String { isZh ? "出错" : "failed" }
    package var onlyEmptyCommits: String { isZh ? "只有提交，没有文件改动" : "Commits only, no file changes" }
    package var noTextChange: String { isZh ? "没有可以显示的文字改动" : "No text changes to show" }
    package var noNewlineAtEnd: String { isZh ? "（文件末尾没有换行）" : "(no newline at the end)" }

    // Going somewhere
    package func openedAppOnly(needsPermission: Bool) -> String {
        guard needsPermission else { return isZh ? "已切到它的应用，但没能定位到那个标签页" : "Its app is in front, but the exact tab was not found" }
        return isZh
            ? "已切到它的应用。想直达那个标签页，请在系统设置里允许 Pulse 使用“自动化”和“辅助功能”"
            : "Its app is in front. To reach the exact tab, allow Pulse under Automation and Accessibility in System Settings"
    }
    package var terminalNotFound: String { isZh ? "没有找到它的终端，可能已经关了" : "Its terminal was not found — it may be closed" }
    package var fileGoneToast: String { isZh ? "这个文件已经不在了" : "That file is no longer there" }

    // Settings
    package var loginNeedsApproval: String { isZh ? "还要在系统设置的“登录项”里允许 Pulse。" : "Allow Pulse under Login Items in System Settings." }
    package var shortcutLabel: String { isZh ? "快捷键" : "Shortcut" }
    package var shortcutTaken: String { isZh ? "这个快捷键被别的应用占用了，换一个。" : "Another app uses this shortcut. Choose another." }
    package var pressShortcut: String { isZh ? "按下新的快捷键…" : "Press the new shortcut…" }
    package var useDefault: String { isZh ? "用默认的" : "Use Default" }
    package var change: String { isZh ? "更改…" : "Change…" }
    package var cancel: String { isZh ? "取消" : "Cancel" }
    package var notificationsSection: String { isZh ? "通知" : "Notifications" }
    package var notificationsNotAsked: String { isZh ? "Pulse 还不能发通知" : "Pulse cannot send notifications yet" }
    package var notificationsOff: String { isZh ? "通知在系统设置里关掉了" : "Notifications are off in System Settings" }
    package var turnOn: String { isZh ? "开启" : "Turn On" }
    package var openSystemSettings: String { isZh ? "打开系统设置" : "Open System Settings" }
    package var notifyWhenDone: String { isZh ? "做完时通知" : "Notify When Done" }
    package func notifyAfter(seconds: Int) -> String {
        guard let time = durationText(ms: Int64(seconds) * 1000) else { return isZh ? "每一次" : "Every Time" }
        return isZh ? "超过\(time)的" : "After \(time)"
    }
    package var never: String { isZh ? "不通知" : "Never" }
    package var notifySoundLabel: String { isZh ? "等你回答或出错时发出声音" : "Sound When One Waits or Fails" }
    package var openingSection: String { isZh ? "打开" : "Opening" }
    package var editorLabel: String { isZh ? "用哪个编辑器看文件" : "Editor for Files" }
    package var automatic: String { isZh ? "正开着的那个" : "Whichever Is Open" }
    package var allowed: String { isZh ? "已允许" : "Allowed" }
    package var accessibilityLabel: String { isZh ? "切到准确的窗口" : "Go to the Exact Window" }
    package var accessibilityHint: String {
        isZh
            ? "需要“辅助功能”权限；没有它，只能切到那个应用。如果列表里已经打开却没生效（更新后会这样），把 Pulse 从列表里删掉，再加一次。"
            : "Needs Accessibility. Without it, Pulse can only bring the app forward. If it is on in the list and has no effect, as after an update, remove Pulse from the list and add it again."
    }
    package var accessibilityAllowedHint: String { isZh ? "直接切到那个窗口。" : "Goes straight to that window." }
    package var agentsHere: String { isZh ? "这台 Mac 上的 Agent" : "On This Mac" }
    package var agentsElsewhere: String { isZh ? "没有装，也支持" : "Also Supported" }
    package var testConnectionLabel: String { isZh ? "Agent 能不能通知到 Pulse" : "Agents Can Reach Pulse" }
    package var reportLabel: String { isZh ? "诊断报告" : "Diagnostics Report" }
    package var disconnectLabel: String { isZh ? "停止使用 Pulse" : "Stop Using Pulse" }
    package var disconnectHint: String {
        isZh ? "只从 Agent 的设置里去掉 Pulse 加的内容。" : "Removes only what Pulse added to the agents’ settings."
    }
    package var update: String { isZh ? "更新" : "Update" }
    package var aboutLine: String { isZh ? "只在这台 Mac 上运行，不联网。" : "Runs on this Mac only. No network." }

    package func connectionStatus(_ connection: AgentConnection, nowMs: Int64) -> String {
        switch connection.state {
        case .installed:
            if let caveat = connection.caveat { return localizedCaveat(caveat) }
            var parts = [isZh ? "已连接" : "Connected"]
            if let ms = connection.diagnostic.lastHeardMs {
                parts.append((isZh ? "最近活动 " : "last heard ") + relativeTime(sinceMs: ms, nowMs: nowMs))
            }
            // Never red for this one: worth knowing before relying on it.
            if !connection.agent.reportsWaits { parts.append(isZh ? "它不会说自己在等你" : "does not say when it waits") }
            return parts.joined(separator: " · ")
        case .needsUpdate: return isZh ? "连接要更新" : "Connection needs an update"
        case .failed(let reason):
            guard isZh else { return "Not connected — \(reason)" }
            return reason == "invalid JSON" ? "它的设置文件有语法错误，没有动它" : "那里已经有一个不是 Pulse 装的插件，没有动它"
        case .notInstalled: return isZh ? "未连接" : "Not connected"
        }
    }

    package func connectionFailed(_ agent: String, _ reason: String) -> String {
        isZh ? "\(agent) 没有连接成功：\(reason)" : "\(agent) was not changed: \(reason)"
    }
    package func reason(_ error: Error) -> String {
        if error is JSONPatcher.PatchError { return isZh ? "它的设置文件读不懂，没有改动" : "its settings file could not be read, and was left as it is" }
        return switch error as? InstallError {
        case .foreignModuleFile: isZh ? "那里已经有一个不是 Pulse 装的插件" : "a plugin Pulse did not install is already there"
        case .ioFailed(let code): String(cString: strerror(code))
        case nil: error.localizedDescription
        }
    }
}

extension AgentConnection {
    package var needsAttention: Bool {
        switch state {
        case .failed, .needsUpdate: true
        case .installed: caveat != nil && caveat != "installed — nothing heard yet"
        case .notInstalled: false
        }
    }
}
