import AppKit
import PulseKit
import SwiftUI

/// Native macOS 26 review window (`NavigationSplitView`): sessions and 14-day history on the left, and on an
/// opaque canvas what one turn said and what it changed. It only reads.
package struct WorkbenchView: View {
    @Bindable var store: AppStore

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
        NavigationSplitView {
            WorkbenchSidebar(store: store)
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
                }

                // Brief / Changes
                HStack(spacing: 10) {
                    Picker("", selection: Binding(
                        get: { store.activeTab },
                        set: { store.setActiveTab($0) }
                    )) {
                        Text(l.summaryTab).tag(DetailTab.summary)
                        Text(diffTabTitle).tag(DetailTab.diff)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 280)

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
                codeDiffTab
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
                    get: { store.activeTab },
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
                codeDiffTab
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        changeNotices
                        if let prompt = turn.outcome.prompt, !prompt.isEmpty {
                            promptBox(prompt)
                        }
                        MarkdownMessageView(
                            text: turn.outcome.summary.isEmpty ? turn.title : turn.outcome.summary,
                            isError: turn.outcome.failed
                        )
                        commitsSection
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
                changeNotices
                if store.selectedDiff == nil && !item.sharedFolderAgents.isEmpty {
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

                commitsSection

                // Execution Timeline (persisted across both .working AND .ready!)
                let steps = stepsFor(rec)
                if !steps.isEmpty {
                    timelineSection(steps: steps)
                }
            }
            .padding(18)
        }
    }

    /// What to know before trusting the changes: whose they may be, and who else touched the same files.
    @ViewBuilder
    private var changeNotices: some View {
        let l = store.l10n
        if let diff = store.selectedDiff {
            ForEach(diff.worktreeCollisions, id: \.self) { collision in
                alertStrip(icon: "exclamationmark.triangle.fill", color: .orange, text: l.worktreeCollisionNotice(collision))
            }
            if diff.summary.hasChanges && !diff.summary.sharedWith.isEmpty {
                alertStrip(icon: "person.2.fill", color: .yellow, text: l.sharedChangesNotice(diff.summary.sharedWith))
            }
            if store.selectedDiffIsLate {
                alertStrip(icon: "clock", color: .yellow, text: l.lateChangesNotice)
            }
        }
    }

    @ViewBuilder
    private var commitsSection: some View {
        if let commits = store.selectedDiff?.commits, !commits.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.l10n.commitsTitle)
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
    }

    // MARK: - Tab 2: Code Diff (Non-Copyable Gutter, Disambiguated Files)

    @ViewBuilder
    private var codeDiffTab: some View {
        let l = store.l10n
        switch store.changesState {
        case .measured(let diff) where diff.summary.hasChanges: changesCanvas(diff)
        case .measured: changesMessage(l.noChanges)
        case .reading: changesMessage(l.readingChanges, busy: true)
        case .noFinishedTurn(let working): changesMessage(working ? l.turnStillRunning : l.nothingToReview)
        case .notMeasured(let canReadNow): changesMessage(l.changesNotRecorded, canReadNow: canReadNow)
        case .startUnknown: changesMessage(l.changesStartUnknown)
        case .unreadable: changesMessage(l.changesUnreadable)
        }
    }

    private func changesMessage(_ text: String, busy: Bool = false, canReadNow: Bool = false) -> some View {
        VStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small) }
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if canReadNow {
                Button(store.l10n.readChangesNow) { store.readChangesNow() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Text(store.l10n.readChangesNowHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func changesCanvas(_ diff: TurnDiff) -> some View {
        let l = store.l10n
        return VStack(spacing: 0) {
            // Diff Toolbar
            HStack(spacing: 8) {
                Text(l.diffSummaryText(diff.summary))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                if diff.truncated {
                    Text(l.truncatedChangesNotice)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                if store.selectedDiffIsLate {
                    Image(systemName: "clock")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .help(l.lateChangesNotice)
                }

                Spacer()

                if store.diffHunkTotal > 0 {
                    Text(store.diffHunkCurrent > 0 ? "\(store.diffHunkCurrent) / \(store.diffHunkTotal)" : l.hunkCount(store.diffHunkTotal))
                        .font(.system(size: 11).monospacedDigit())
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
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))

            Divider().opacity(0.35)

            if !diff.files.isEmpty {
                HSplitView {
                    // Changed Files Pane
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
                // Commits only (empty or merge commits): the brief lists them.
                changesMessage(l.noChanges)
            }
        }
    }

    private func fileRow(label: String, stat: DiffFile?, isSelected: Bool, onSelect: @escaping () -> Void) -> some View {
        let l = store.l10n
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let stat {
                    let badge = stat.isDeleted ? "D" : (stat.isUntracked ? "A" : "M")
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

    // MARK: - Subcomponents & Helpers

    private func metadataStrip(
        agent: AgentID,
        project: String?,
        branch: String?,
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
        case "A": return .green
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

/// The left column: live sessions, and 14 days of searchable history.
package struct WorkbenchSidebar: View {
    @Bindable var store: AppStore
    @State private var sidebarMode: SidebarMode = .live

    private enum SidebarMode {
        case live
        case history
    }

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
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
        .onChange(of: store.selectedReviewed?.id, initial: true) { _, turn in
            if turn != nil { sidebarMode = .history }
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
                if case .ready(let o) = rec.status, let d = o.diffSummary, d.hasChanges {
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
                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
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
}
