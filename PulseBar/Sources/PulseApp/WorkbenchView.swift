import AppKit
import PulseKit
import SwiftUI

/// Native macOS 26 Review & Command Workbench (`NavigationSplitView`).
/// Left sidebar stays translucent; right review canvas is crisp, high-contrast opaque `textBackgroundColor`
/// with Brief & Timeline, Code Diff (non-copyable gutter + Stage / Safe Revert), Live Terminal, and Command Composer.
package struct WorkbenchView: View {
    @Bindable var store: AppStore

    @State private var sidebarMode: SidebarMode = .live
    @State private var composerText: String = ""
    @State private var showingWorktreeSheet: Bool = false
    @State private var worktreeRepoPath: String = ""
    @State private var worktreeBranch: String = ""
    @State private var worktreeAgent: AgentID = .claude
    @State private var pendingRevertFile: DiffFile?

    private enum SidebarMode: String, CaseIterable {
        case live
        case history
    }

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 250, ideal: 295, max: 370)
        } detail: {
            detailCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    store.updateSetting { $0.groupByProject.toggle() }
                } label: {
                    Image(systemName: store.settings.groupByProject ? "folder.fill" : "folder")
                }
                .help(store.l10n.groupByProjectLabel)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if store.projection.readyCount > 0 {
                    Button {
                        store.markAllSeen()
                    } label: {
                        Label(store.l10n.markAllSeen, systemImage: "checkmark.circle")
                    }
                }
                Button {
                    prepareWorktreeSheet()
                } label: {
                    Label(store.l10n.spawnWorktreeAction, systemImage: "arrow.triangle.branch")
                }
                .help(store.l10n.spawnWorktreeAction)

                Button {
                    store.toggleWorkbenchPinned()
                } label: {
                    Image(systemName: store.workbenchPinned ? "pin.fill" : "pin")
                }
                .help(store.workbenchPinned ? store.l10n.unpinPanel : store.l10n.pinPanel)

                Button {
                    store.onOpenSettings?(nil)
                } label: {
                    Image(systemName: "gearshape")
                }
                .help(store.l10n.settingsMenu)
            }
        }
        .sheet(isPresented: $showingWorktreeSheet) {
            worktreeSheet
        }
        .confirmationDialog(
            store.l10n.isZh ? "确认安全回滚该文件？" : "Safely revert this file?",
            isPresented: Binding(
                get: { pendingRevertFile != nil },
                set: { if !$0 { pendingRevertFile = nil } }
            ),
            presenting: pendingRevertFile
        ) { file in
            Button(store.l10n.revertFileAction, role: .destructive) {
                store.revertDiffFile(file)
                pendingRevertFile = nil
            }
            Button(store.l10n.isZh ? "取消" : "Cancel", role: .cancel) {
                pendingRevertFile = nil
            }
        } message: { file in
            Text(store.l10n.isZh
                ? "Pulse 会先通过 `git stash create`（或临时目录备份）保存当前修改，再恢复 \(file.path) 到 HEAD。"
                : "Pulse creates a safety backup ref via `git stash create` (or temp backup for untracked files) before restoring \(file.path) to HEAD.")
        }
    }

    // MARK: - Sidebar (Live Sessions + 14-Day Searchable History)

    private var sidebar: some View {
        let l = store.l10n
        return VStack(spacing: 0) {
            // Mode Picker (Live vs 14-Day History)
            Picker("", selection: $sidebarMode) {
                Text(l.isZh ? "实时会话 (\(store.projection.items.count))" : "Live (\(store.projection.items.count))")
                    .tag(SidebarMode.live)
                Text(l.isZh ? "14天历史 (\(store.historyTurns.count))" : "History (\(store.historyTurns.count))")
                    .tag(SidebarMode.history)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)

            // Search Field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if sidebarMode == .live {
                    TextField(l.filterPlaceholder, text: $store.filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !store.filterText.isEmpty {
                        Button { store.clearFilter() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                } else {
                    TextField(l.historySearchLabel, text: Binding(
                        get: { store.historySearchQuery },
                        set: { store.searchHistory($0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    if !store.historySearchQuery.isEmpty {
                        Button { store.searchHistory("") } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider().opacity(0.35)

            if sidebarMode == .live {
                liveSidebarList
            } else {
                historySidebarList
            }

            if let toast = store.toastMessage {
                Divider().opacity(0.3)
                HStack(spacing: 6) {
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                    Spacer()
                    if store.toastAllowsUndo && store.canUndo {
                        Button(l.undoAction) { store.undoLastAction() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.10))
            }
        }
    }

    private var liveSidebarList: some View {
        let proj = store.projection
        let isSearching = !store.filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let showQuietFold = !isSearching && !proj.activeItems.isEmpty && !proj.quietItems.isEmpty

        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 4) {
                if store.visibleItems.isEmpty {
                    VStack(spacing: 6) {
                        Text(store.l10n.emptyTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(store.l10n.emptySubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                } else if store.settings.groupByProject {
                    ForEach(store.groupedVisibleItems) { group in
                        Text(group.name)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                        ForEach(group.items) { item in
                            workbenchSidebarRow(item)
                        }
                    }
                } else {
                    ForEach(store.visibleItems) { item in
                        workbenchSidebarRow(item)
                    }
                }

                if showQuietFold {
                    Button {
                        store.quietExpanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: store.quietExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text(store.l10n.quietFoldLabel(proj.quietItems.count))
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
    }

    private func workbenchSidebarRow(_ item: InboxItem) -> some View {
        let rec = item.record
        let isSelected = store.selectedReviewed == nil && store.selectedItem?.record.key == rec.key
        let hasDecision = store.pendingDecisions[rec.key] != nil
        let hasQueued = store.queuedPrompts[rec.key] != nil
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StatusDotBadge(status: rec.status)
                agentIconView(rec.agent, size: 13)
                Text(rec.displayTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(store.l10n.relativeTime(sinceMs: rec.lastEventMs, nowMs: nowMs))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 6) {
                if let project = rec.projectName {
                    Text(rec.branch.map { "\(project) · \($0)" } ?? project)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if hasDecision {
                    Text(store.l10n.isZh ? "待批准" : "Approve?")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red.opacity(0.18), in: Capsule())
                        .foregroundStyle(.red)
                } else if hasQueued {
                    Text(store.l10n.isZh ? "已排队" : "Queued")
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.purple.opacity(0.16), in: Capsule())
                        .foregroundStyle(.purple)
                } else if case .ready(let o) = rec.status, let d = o.diffSummary, d.hasChanges {
                    Text("+\(d.additions) −\(d.deletions)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.15) : (hasDecision ? Color.red.opacity(0.07) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            store.select(rec.key)
        }
        .contextMenu {
            if item.landingPlan.canJump {
                Button(store.l10n.goToTerminal) { store.jumpToSession(item) }
            }
            if rec.status.isWaiting || rec.status.isReady {
                Button(rec.status.isWaiting ? store.l10n.dismissWait : store.l10n.markSeen) {
                    store.dismissOrMarkSeen(rec.key)
                }
            }
            if !rec.cwd.isEmpty {
                Button(store.l10n.spawnWorktreeAction) {
                    worktreeRepoPath = rec.cwd
                    worktreeBranch = ""
                    worktreeAgent = rec.agent
                    showingWorktreeSheet = true
                }
            }
            Divider()
            Button(store.l10n.archiveSessionAction, role: .destructive) {
                store.archiveSession(rec.key)
            }
        }
    }

    private var historySidebarList: some View {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 4) {
                if store.historyTurns.isEmpty {
                    Text(store.l10n.isZh ? "暂无已验收的历史记录" : "No reviewed history yet")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(24)
                        .frame(maxWidth: .infinity)
                } else {
                    ForEach(store.historyTurns) { turn in
                        let isSelected = store.selectedReviewed?.id == turn.id
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                agentIconView(turn.agent, size: 12)
                                Text(turn.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(store.l10n.relativeTime(sinceMs: turn.reviewedAtMs, nowMs: nowMs))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            HStack(spacing: 6) {
                                if let proj = turn.projectName {
                                    Text(turn.branch.map { "\(proj) · \($0)" } ?? proj)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if turn.outcome.failed {
                                    Text(store.l10n.isZh ? "出错" : "Failed")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.selectReviewed(turn)
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    // MARK: - Detail Canvas (Opaque High-Contrast Surface)

    @ViewBuilder
    private var detailCanvas: some View {
        if let reviewed = store.selectedReviewed {
            reviewedDetailView(reviewed)
        } else if let item = store.selectedItem {
            liveSessionDetailView(item)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text(store.l10n.emptyTitle)
                    .font(.system(size: 14, weight: .semibold))
                Text(store.l10n.emptySubtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func liveSessionDetailView(_ item: InboxItem) -> some View {
        let rec = item.record
        let l = store.l10n
        let decision = store.pendingDecisions[rec.key]
        let bridgeCap = store.bridgeCapability(for: item)

        return VStack(spacing: 0) {
            // Top Detail Header
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    StatusDotBadge(status: rec.status)
                    agentIconView(rec.agent, size: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rec.displayTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        metadataStrip(
                            agent: rec.agent,
                            project: rec.projectName,
                            branch: rec.branch,
                            model: rec.model,
                            contextPercent: rec.contextPercent,
                            durationMs: durationFor(rec),
                            verification: verificationFor(rec)
                        )
                    }
                    Spacer(minLength: 8)

                    if item.landingPlan.canJump {
                        Button {
                            store.jumpToSession(item)
                        } label: {
                            Label(
                                item.landingPlan.attachCommand != nil ? l.copyAttach : l.goToTerminal,
                                systemImage: "arrow.up.forward.square"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    if rec.status.isWaiting || rec.status.isReady {
                        Button(rec.status.isWaiting ? l.dismissWait : l.markSeen) {
                            store.dismissOrMarkSeen(rec.key)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if rec.status.isWorking && store.settings.terminalControlEnabled && (bridgeCap.isSupported || rec.pid > 1) {
                        Button(role: .destructive) {
                            store.interruptSession(rec.key)
                        } label: {
                            Label(l.interruptAction, systemImage: "stop.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                // Synchronous Interactive Permission Approval Banner
                if let decision {
                    permissionApprovalBanner(decision, forKey: rec.key)
                }

                // 3-Tab Switcher
                HStack(spacing: 10) {
                    Picker("", selection: Binding(
                        get: { store.activeTab },
                        set: { store.setActiveTab($0) }
                    )) {
                        Text(l.summaryTab).tag(DetailTab.summary)
                        Text(diffTabTitle).tag(DetailTab.diff)
                        Text(bridgeCap.isSupported ? "\(l.terminalTab) (\(bridgeCap.label))" : l.terminalTab)
                            .tag(DetailTab.terminal)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)

                    Spacer()

                    Button {
                        store.copySelectedText()
                    } label: {
                        Label(l.copyText, systemImage: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))

            Divider().opacity(0.4)

            // Tab Body
            switch store.activeTab {
            case .summary:
                briefAndTimelineTab(item: item)
            case .diff:
                codeDiffTab(cwd: rec.cwd)
            case .terminal:
                liveTerminalTab(item: item, capability: bridgeCap)
            }

            // Bottom Follow-Up / Queue Next Prompt Composer
            if !rec.closed && store.settings.terminalControlEnabled && bridgeCap.isSupported {
                Divider().opacity(0.4)
                commandComposer(for: item)
            }
        }
    }

    private func reviewedDetailView(_ turn: ReviewedTurn) -> some View {
        let l = store.l10n
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    agentIconView(turn.agent, size: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(turn.title)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        metadataStrip(
                            agent: turn.agent,
                            project: turn.projectName,
                            branch: turn.branch,
                            model: turn.outcome.model,
                            contextPercent: turn.outcome.contextPercent,
                            durationMs: turn.outcome.durationMs,
                            verification: turn.outcome.verification
                        )
                    }
                    Spacer()
                    Button(l.restoreToInbox) {
                        store.restoreReviewedTurn(turn)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Picker("", selection: Binding(
                    get: { store.activeTab == .terminal ? .summary : store.activeTab },
                    set: { store.setActiveTab($0) }
                )) {
                    Text(l.summaryTab).tag(DetailTab.summary)
                    Text(diffTabTitle).tag(DetailTab.diff)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 280)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))

            Divider().opacity(0.4)

            if store.activeTab == .diff {
                codeDiffTab(cwd: turn.cwd)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let prompt = turn.outcome.prompt, !prompt.isEmpty {
                            promptBox(prompt)
                        }
                        MarkdownMessageView(
                            text: turn.outcome.summary.isEmpty ? turn.title : turn.outcome.summary,
                            isError: turn.outcome.failed
                        )
                        if !turn.outcome.steps.isEmpty {
                            timelineSection(steps: turn.outcome.steps)
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

    // MARK: - Tab 1: Brief & Execution Timeline

    private func briefAndTimelineTab(item: InboxItem) -> some View {
        let rec = item.record
        let l = store.l10n

        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                // Cross-worktree collision & shared-folder alerts
                if let collisions = store.selectedDiff?.worktreeCollisions, !collisions.isEmpty {
                    ForEach(collisions, id: \.self) { col in
                        alertStrip(
                            icon: "exclamationmark.triangle.fill",
                            color: .orange,
                            text: l.worktreeCollisionNotice(col)
                        )
                    }
                }
                if !item.sharedFolderAgents.isEmpty {
                    alertStrip(
                        icon: "folder.badge.person.crop",
                        color: .yellow,
                        text: l.sharedFolderNotice(item.sharedFolderAgents)
                    )
                }

                // Current / Turn Prompt
                if let prompt = promptFor(rec), !prompt.isEmpty {
                    promptBox(prompt)
                }

                // Main Content (Waiting Prompt / Ready Summary / Working Progress)
                switch rec.status {
                case .waiting(let w):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(l.waitLabel(w.kind))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.red)
                        MarkdownMessageView(text: w.prompt.isEmpty ? l.waitLabel(w.kind) : w.prompt, isError: false)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.red.opacity(0.22), lineWidth: 0.8))

                case .ready(let o):
                    if let v = o.verification, v.status == .failed, let excerpt = v.errorExcerpt, !excerpt.isEmpty {
                        alertStrip(icon: "xmark.octagon.fill", color: .red, text: "\(v.command): \(excerpt)")
                    }
                    MarkdownMessageView(
                        text: o.summary.isEmpty ? (l.isZh ? "本轮已完成，未返回文本摘要。" : "Turn completed without a text summary.") : o.summary,
                        isError: o.failed
                    )

                case .working(let w):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(w.currentTool.map { l.isZh ? "正在执行：\($0)" : "Running: \($0)" } ?? (l.isZh ? "正在思考与执行中…" : "Working…"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    if !rec.lastWords.isEmpty {
                        MarkdownMessageView(text: rec.lastWords, isError: false)
                            .opacity(0.85)
                    }

                case .idle:
                    if !rec.lastWords.isEmpty {
                        MarkdownMessageView(text: rec.lastWords, isError: false)
                    } else {
                        Text(l.isZh ? "会话当前处于空闲状态。" : "Session is currently idle.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                }

                // Commits made during this turn
                if let commits = store.selectedDiff?.commits, !commits.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(l.commitsTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        ForEach(commits) { commit in
                            HStack(spacing: 8) {
                                Text(String(commit.sha.prefix(7)))
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                                Text(commit.subject)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                }

                // Execution Timeline (persisted across both .working AND .ready!)
                let steps = stepsFor(rec)
                if !steps.isEmpty {
                    timelineSection(steps: steps)
                }
            }
            .padding(18)
        }
    }

    // MARK: - Tab 2: Code Diff (Non-Copyable Gutter, Disambiguated Files, Stage & Safe Revert)

    private func codeDiffTab(cwd: String) -> some View {
        let l = store.l10n
        return VStack(spacing: 0) {
            // Diff Toolbar
            HStack(spacing: 8) {
                if let diff = store.selectedDiff {
                    Text(l.diffSummaryText(diff.summary))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                } else if store.loadingDiff {
                    ProgressView().controlSize(.mini)
                    Text(l.isZh ? "正在计算代码改动…" : "Measuring changes…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text(l.isZh ? "暂无代码改动快照" : "No diff snapshot yet")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if store.diffHunkTotal > 0 {
                    Text(store.diffHunkCurrent > 0 ? "\(store.diffHunkCurrent) / \(store.diffHunkTotal)" : "\(store.diffHunkTotal) hunks")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Button {
                    store.jumpDiffHunk(delta: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l.prevHunkHelp)
                .disabled(store.diffHunkTotal == 0)

                Button {
                    store.jumpDiffHunk(delta: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l.nextHunkHelp)
                .disabled(store.diffHunkTotal == 0)

                Button {
                    store.refreshSelectedDiff()
                } label: {
                    Label(l.refreshDiffAction, systemImage: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(cwd.isEmpty || store.loadingDiff)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))

            Divider().opacity(0.35)

            if let diff = store.selectedDiff, diff.summary.hasChanges {
                HSplitView {
                    // Changed Files Pane (Disambiguated paths + Open / Stage / Safe Revert)
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 3) {
                            fileRow(
                                label: l.isZh ? "全部改动 (\(diff.files.count))" : "All files (\(diff.files.count))",
                                stat: nil,
                                isSelected: store.selectedDiffFile == nil,
                                onSelect: { store.selectedDiffFile = nil }
                            )
                            Divider().opacity(0.25).padding(.vertical, 2)

                            let disambiguated = disambiguatedNames(for: diff.files.map(\.path))
                            ForEach(diff.files) { file in
                                fileRow(
                                    label: disambiguated[file.path] ?? file.path,
                                    stat: file,
                                    isSelected: store.selectedDiffFile == file.path,
                                    onSelect: { store.selectedDiffFile = file.path }
                                )
                            }
                        }
                        .padding(8)
                    }
                    .frame(minWidth: 210, idealWidth: 250, maxWidth: 320)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.3))

                    // Native Diff Canvas (Separate non-copyable clickable line-number gutter!)
                    NativeDiffView(
                        patch: diff.unifiedPatch,
                        selectedFile: store.selectedDiffFile,
                        hunkNonce: store.diffHunkNonce,
                        hunkDelta: store.diffHunkDelta,
                        scrollToFilePath: store.diffScrollToFilePath,
                        scrollToFileNonce: store.diffScrollToFileNonce,
                        onHunkStateChange: { cur, total in
                            store.diffHunkCurrent = cur
                            store.diffHunkTotal = total
                        },
                        onOpenLine: { relPath, line in
                            store.openDiffFileInEditor(relPath, line: line)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 8) {
                    Text(l.isZh ? "本轮没有检测到工作区文件改动" : "No file changes detected for this turn")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    if !cwd.isEmpty {
                        Button(l.refreshDiffAction) { store.refreshSelectedDiff() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func fileRow(label: String, stat: DiffFile?, isSelected: Bool, onSelect: @escaping () -> Void) -> some View {
        let l = store.l10n
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let stat {
                    let badge = stat.isDeleted ? "D" : (stat.isUntracked ? "?" : "M")
                    Text(badge)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(fileStatusColor(badge))
                        .frame(width: 12)
                }
                Text(label)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let stat {
                    Text("+\(stat.additions) −\(stat.deletions)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if let stat, isSelected {
                HStack(spacing: 6) {
                    Button {
                        store.openDiffFileInEditor(stat.path)
                    } label: {
                        Label(l.openInEditor, systemImage: "arrow.up.forward.app")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    if store.settings.gitWriteActionsEnabled {
                        Button(l.stageFileAction) {
                            store.stageDiffFile(stat.path, unstage: false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(store.busyGitAction)

                        Button(l.revertFileAction, role: .destructive) {
                            pendingRevertFile = stat
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(store.busyGitAction)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    // MARK: - Tab 3: Live Terminal Peek

    private func liveTerminalTab(item: InboxItem, capability: BridgeCapability) -> some View {
        let l = store.l10n
        return Group {
            if !store.settings.terminalControlEnabled {
                VStack(spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(l.isZh ? "终端控制桥未启用" : "Terminal Control Bridge is off")
                        .font(.system(size: 14, weight: .semibold))
                    Text(l.isZh
                        ? "启用后，可在工作台实时查看 tmux / WezTerm / Kitty / iTerm2 终端输出，直接发送追问、排队下一条指令或发送 Ctrl-C。"
                        : "Enable to view live output from tmux, WezTerm, Kitty, or iTerm2, send follow-ups, queue next prompts, and send Ctrl-C.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button(l.isZh ? "立即启用终端控制桥" : "Enable Terminal Control Bridge") {
                        store.updateSetting { $0.terminalControlEnabled = true }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !capability.isSupported {
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.on.rectangle.slash")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text(l.isZh ? "当前终端宿主不支持实时读取" : "Live peek unavailable for this terminal host")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(l.isZh
                        ? "实时终端输出与追问发送支持 tmux、WezTerm、Kitty 与 iTerm2。你仍可直接跳转到该窗口。"
                        : "Live output & follow-up dispatch support tmux, WezTerm, Kitty, and iTerm2. You can still jump directly to this window.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    if item.landingPlan.canJump {
                        Button(l.goToTerminal) { store.jumpToSession(item) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                        Text("\(capability.label) · \(l.isZh ? "每秒实时刷新" : "Live 1Hz")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            store.refreshTerminalOutputNow()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))

                    Divider().opacity(0.3)

                    ScrollView([.vertical, .horizontal], showsIndicators: true) {
                        if let err = store.terminalError, store.terminalOutput.isEmpty {
                            Text(err)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.orange)
                                .padding(14)
                        } else {
                            Text(store.terminalOutput.isEmpty ? (l.isZh ? "（等待输出…）" : "(Waiting for output…)") : store.terminalOutput)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
        }
    }

    // MARK: - Bottom Command Composer (Follow-Up Send + Auto-Dispatched Queued Prompt)

    private func commandComposer(for item: InboxItem) -> some View {
        let rec = item.record
        let l = store.l10n
        let isWorking = rec.status.isWorking
        let queued = store.queuedPrompts[rec.key]

        return VStack(alignment: .leading, spacing: 6) {
            if let queued {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.purple)
                        .font(.system(size: 11))
                    Text(l.isZh ? "排队中：\(queued.text)" : "Queued next: \(queued.text)")
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    Spacer()
                    Button(l.isZh ? "取消排队" : "Cancel") {
                        store.clearQueuedPrompt(for: rec.key)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            HStack(spacing: 8) {
                TextField(
                    isWorking ? l.queueNextPlaceholder : l.sendFollowUpPlaceholder,
                    text: $composerText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onSubmit {
                    submitComposer(for: item, queue: isWorking)
                }

                if isWorking {
                    Button(l.queueAction) {
                        submitComposer(for: item, queue: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .controlSize(.small)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button(l.sendAction) {
                        submitComposer(for: item, queue: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
    }

    private func submitComposer(for item: InboxItem, queue: Bool) {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        composerText = ""
        if queue {
            store.queueNextPrompt(for: item.record.key, text: text)
        } else {
            store.sendFollowUp(to: item.record.key, text: text)
        }
    }

    // MARK: - Interactive Permission Banner & Worktree Sheet

    private func permissionApprovalBanner(_ decision: DecisionRequest, forKey key: SessionKey) -> some View {
        let l = store.l10n
        return HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 16))
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.isZh ? "同步权限请求：\(decision.tool)" : "Permission Request: \(decision.tool)")
                    .font(.system(size: 12.5, weight: .semibold))
                if !decision.prompt.isEmpty {
                    Text(decision.prompt)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button(l.approveAction) {
                store.approveDecision(for: key)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)

            Button(l.denyAction, role: .destructive) {
                store.denyDecision(for: key)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.red.opacity(0.28), lineWidth: 1))
    }

    private var worktreeSheet: some View {
        let l = store.l10n
        return VStack(alignment: .leading, spacing: 14) {
            Text(l.isZh ? "派生隔离 Git Worktree 并启动 Agent" : "Spawn Isolated Git Worktree & Launch Agent")
                .font(.system(size: 15, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text(l.isZh ? "仓库目录" : "Repository path")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("/path/to/repo", text: $worktreeRepoPath)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(l.isZh ? "新分支名" : "New branch name")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("feat/parallel-task", text: $worktreeBranch)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(l.isZh ? "启动 Agent" : "Agent to launch")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: $worktreeAgent) {
                    ForEach(AgentID.allCases, id: \.self) { agent in
                        Text(agent.displayName).tag(agent)
                    }
                }
                .labelsHidden()
            }

            HStack {
                Spacer()
                Button(l.isZh ? "取消" : "Cancel") {
                    showingWorktreeSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button(l.isZh ? "创建并启动" : "Create & Launch") {
                    let repo = worktreeRepoPath
                    let branch = worktreeBranch
                    let agent = worktreeAgent
                    showingWorktreeSheet = false
                    store.spawnWorktreeSession(repoPath: repo, branchName: branch, agent: agent)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(worktreeRepoPath.isEmpty || worktreeBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    // MARK: - Subcomponents & Helpers

    private func metadataStrip(
        agent: AgentID,
        project: String?,
        branch: String?,
        model: String?,
        contextPercent: Int?,
        durationMs: Int64?,
        verification: VerificationSignal?
    ) -> some View {
        HStack(spacing: 8) {
            Text(agent.displayName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            if let project {
                Text(branch.map { "\(project) · \($0)" } ?? project)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let model, !model.isEmpty {
                Text(model)
                    .font(.system(size: 10.5, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            if let ctx = contextPercent {
                Text("ctx \(ctx)%")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(ctx >= 80 ? Color.orange : Color.secondary)
            }
            if let dur = durationMs.flatMap({ store.l10n.durationText(ms: $0) }) {
                Text(dur)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            if let v = verification {
                let color: Color = switch v.status {
                case .passed: .green
                case .failed: .red
                case .ran: .secondary
                }
                Text(store.l10n.verificationLabel(v))
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(color.opacity(0.14), in: Capsule())
                    .foregroundStyle(color)
            }
        }
    }

    private func promptBox(_ prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store.l10n.currentPromptTitle)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(prompt)
                .font(.system(size: 12))
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func timelineSection(steps: [TurnStep]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(store.l10n.recentStepsTitle)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(steps) { step in
                    HStack(spacing: 8) {
                        Image(systemName: step.isError ? "xmark.circle.fill" : "checkmark.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(step.isError ? Color.red : Color.secondary)
                        Text(step.tool)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        if !step.target.isEmpty {
                            Text(step.target)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if let ms = step.durationMs, ms >= 500 {
                            Text(String(format: "%.1fs", Double(ms) / 1000.0))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(step.isError ? Color.red.opacity(0.08) : Color.primary.opacity(0.03))
                    )
                }
            }
        }
    }

    private func alertStrip(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var diffTabTitle: String {
        let base = store.l10n.diffTab
        if let s = store.selectedDiff?.summary, s.hasChanges {
            return "\(base) (\(s.fileCount))"
        }
        return base
    }

    private func prepareWorktreeSheet() {
        worktreeRepoPath = store.selectedDiff?.repoRoot ?? store.selectedItem?.record.cwd ?? ""
        worktreeBranch = ""
        worktreeAgent = store.selectedItem?.record.agent ?? .claude
        showingWorktreeSheet = true
    }

    private func durationFor(_ rec: SessionRecord) -> Int64? {
        if case .ready(let o) = rec.status { return o.durationMs }
        if case .working(let w) = rec.status {
            return Int64(Date().timeIntervalSince1970 * 1000) - w.startedAtMs
        }
        return nil
    }

    private func verificationFor(_ rec: SessionRecord) -> VerificationSignal? {
        if case .ready(let o) = rec.status { return o.verification }
        return rec.latestVerification
    }

    private func promptFor(_ rec: SessionRecord) -> String? {
        if case .ready(let o) = rec.status { return o.prompt ?? rec.currentPrompt }
        return rec.currentPrompt
    }

    private func stepsFor(_ rec: SessionRecord) -> [TurnStep] {
        switch rec.status {
        case .working(let w): return w.recentSteps
        case .ready(let o): return o.steps
        default: return []
        }
    }

    private func fileStatusColor(_ status: String) -> Color {
        switch status {
        case "A", "?": return .green
        case "D": return .red
        default: return .orange
        }
    }

    /// Disambiguates duplicate basenames (e.g. `PulseApp/Models.swift` vs `PulseKit/Models.swift`).
    private func disambiguatedNames(for paths: [String]) -> [String: String] {
        var counts: [String: Int] = [:]
        for p in paths {
            let base = (p as NSString).lastPathComponent
            counts[base, default: 0] += 1
        }
        var result: [String: String] = [:]
        for p in paths {
            let base = (p as NSString).lastPathComponent
            if (counts[base] ?? 0) <= 1 {
                result[p] = base
            } else {
                let parts = p.split(separator: "/")
                result[p] = parts.suffix(2).joined(separator: "/")
            }
        }
        return result
    }
}
