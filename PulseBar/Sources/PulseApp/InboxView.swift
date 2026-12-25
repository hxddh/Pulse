import AppKit
import PulseKit
import SwiftUI

/// Fast 420pt Quick-Glance & Quick-Approve Popover hosted inside `NSGlassEffectView`.
/// Designed for sub-second triage (approve permissions, scan status, jump to terminal,
/// or launch the full resizable Workbench window). Zero nested glass-on-glass stacking.
package struct InboxView: View {
    @Bindable var store: AppStore
    @FocusState private var filterFocused: Bool

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
        VStack(spacing: 0) {
            headerBar
            if store.isFiltering || !store.filterText.isEmpty {
                filterBar
            }
            Divider().opacity(0.35)

            if shouldShowSetupBanner {
                setupBanner
                Divider().opacity(0.3)
            }

            if store.projection.items.isEmpty && store.historyTurns.isEmpty {
                emptyState
            } else {
                sessionList
            }

            if let toast = store.toastMessage {
                toastBar(toast)
            } else if store.projection.readyCount > 1 || !store.projection.items.isEmpty {
                footerBar
            }
        }
        .frame(width: 420)
        .onChange(of: store.isFiltering) { _, active in
            if active { filterFocused = true }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        let proj = store.projection
        let l = store.l10n
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(l.headerTitle(waiting: proj.waitingCount, ready: proj.readyCount, failed: proj.failedCount, working: proj.workingCount))
                    .font(.system(size: 13.5, weight: .semibold))
                if let sub = l.headerSubtitle(waiting: proj.waitingCount, ready: proj.readyCount, working: proj.workingCount) {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            Button {
                store.openInWorkbench(key: store.selectedKey, tab: nil)
            } label: {
                Label(l.expandReview, systemImage: "macwindow.on.rectangle")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .help(l.openWorkbench)

            headerIconButton(
                systemName: "magnifyingglass",
                active: store.isFiltering || !store.filterText.isEmpty,
                help: l.isZh ? "筛选 (/)" : "Filter (/)"
            ) {
                if store.isFiltering {
                    store.clearFilter()
                } else {
                    store.isFiltering = true
                    filterFocused = true
                }
            }

            headerIconButton(
                systemName: store.isPinned ? "pin.fill" : "pin",
                active: store.isPinned,
                help: store.isPinned ? l.unpinPanel : l.pinPanel
            ) {
                store.togglePinned()
            }

            headerIconButton(
                systemName: "gearshape",
                active: false,
                help: l.settingsMenu
            ) {
                if !store.isPinned { store.onClosePanel?() }
                store.onOpenSettings?(nil)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func headerIconButton(systemName: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 24)
                .background(active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05), in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField(store.l10n.filterPlaceholder, text: $store.filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($filterFocused)
            if !store.filterText.isEmpty {
                Button {
                    store.clearFilter()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Dismissible First-Run Setup Banner

    private var shouldShowSetupBanner: Bool {
        guard !store.settings.dismissedSetup else { return false }
        let anyInstalled = store.connections.contains { $0.state == .installed || $0.state.isNeedsUpdate }
        let anyPresent = store.connections.contains { $0.presentOnMac }
        return !anyInstalled && anyPresent
    }

    private var setupBanner: some View {
        let presentAgents = store.connections.filter(\.presentOnMac).map(\.agent.shortName)
        let l = store.l10n
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l.isZh ? "检测到本机编码 Agent" : "Coding agents detected")
                    .font(.system(size: 12, weight: .semibold))
                Text(presentAgents.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(l.connectAll) {
                store.connectAllPresent()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isInstallingHooks)

            Button {
                store.dismissSetupBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(l.isZh ? "暂时隐藏" : "Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.08))
    }

    // MARK: - Session List

    private var sessionList: some View {
        let proj = store.projection
        let isSearching = !store.filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let displayed = store.visibleItems
        let showQuietFold = !isSearching && !proj.activeItems.isEmpty && !proj.quietItems.isEmpty
        let reviewed = store.historyTurns.prefix(12)

        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 4) {
                ForEach(displayed) { item in
                    PopoverSessionRow(
                        item: item,
                        isSelected: store.selectedItem?.record.key == item.record.key,
                        pendingDecision: store.pendingDecisions[item.record.key],
                        queuedPrompt: store.queuedPrompts[item.record.key],
                        rowNotice: store.rowNotice?.key == item.record.key ? store.rowNotice?.text : nil,
                        l10n: store.l10n,
                        onSelect: { store.select(item.record.key) },
                        onOpenWorkbench: { store.openInWorkbench(key: item.record.key, tab: nil) },
                        onJump: { store.jumpToSession(item) },
                        onDismissOrSeen: { store.dismissOrMarkSeen(item.record.key) },
                        onApprove: { store.approveDecision(for: item.record.key) },
                        onDeny: { store.denyDecision(for: item.record.key) }
                    )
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
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !reviewed.isEmpty && !isSearching {
                    Button {
                        store.reviewedExpanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: store.reviewedExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text(store.l10n.reviewedFoldLabel(store.historyTurns.count))
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if store.reviewedExpanded {
                        ForEach(Array(reviewed)) { turn in
                            HStack(spacing: 8) {
                                agentIconView(turn.agent, size: 13)
                                    .opacity(0.75)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(turn.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .lineLimit(1)
                                    if let project = turn.projectName {
                                        Text(project)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                Button(store.l10n.restoreToInbox) {
                                    store.restoreReviewedTurn(turn)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                store.openReviewedInWorkbench(turn)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxHeight: 430)
    }

    // MARK: - Empty State & Footer

    private var emptyState: some View {
        let l = store.l10n
        return VStack(spacing: 8) {
            if let brand = PulseResources.brandMark() {
                Image(nsImage: brand)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .foregroundStyle(.secondary)
                    .opacity(0.6)
            }
            Text(l.emptyTitle)
                .font(.system(size: 13, weight: .semibold))
            Text(l.emptySubtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }

    private var footerBar: some View {
        let l = store.l10n
        return VStack(spacing: 0) {
            Divider().opacity(0.3)
            HStack(spacing: 10) {
                Text(l.isZh ? "Space 工作台 · ↩ 跳转 · ⌘D 验收" : "Space Workbench · ↩ Jump · ⌘D Seen")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                if store.projection.readyCount > 1 {
                    Button(l.markAllSeen) {
                        store.markAllSeen()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func toastBar(_ text: String) -> some View {
        VStack(spacing: 0) {
            Divider().opacity(0.3)
            HStack(spacing: 8) {
                Text(text)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if store.toastAllowsUndo && store.canUndo {
                    Button(store.l10n.undoAction) {
                        store.undoLastAction()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.10))
        }
    }
}

// MARK: - Clean 3-Line Quick-Glance Row with Inline Approve/Deny

private struct PopoverSessionRow: View {
    let item: InboxItem
    let isSelected: Bool
    let pendingDecision: DecisionRequest?
    let queuedPrompt: QueuedPrompt?
    let rowNotice: String?
    let l10n: L10n
    let onSelect: () -> Void
    let onOpenWorkbench: () -> Void
    let onJump: () -> Void
    let onDismissOrSeen: () -> Void
    let onApprove: () -> Void
    let onDeny: () -> Void

    @State private var isHovered = false

    var body: some View {
        let rec = item.record
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        VStack(alignment: .leading, spacing: 5) {
            // Line 1: Status dot + Agent icon + Title + Time
            HStack(spacing: 6) {
                StatusDotBadge(status: rec.status)
                agentIconView(rec.agent, size: 13)
                Text(rec.displayTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                statusPill(rec.status)
                Text(l10n.relativeTime(sinceMs: rec.lastEventMs, nowMs: nowMs))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            // Line 2: Primary Signal (NEVER truncated away by repo/branch!)
            if let primary = primarySignal(rec) {
                Text(primary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(primarySignalColor(rec))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Line 3: Compact metadata + Inline Actions
            HStack(spacing: 6) {
                if let project = rec.projectName {
                    Text(rec.branch.map { "\(project) · \($0)" } ?? project)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let ctx = rec.contextPercent {
                    Text("\(ctx)%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(ctx >= 80 ? Color.orange : Color.secondary)
                }
                if queuedPrompt != nil {
                    Text(l10n.isZh ? "已排队" : "Queued")
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.purple.opacity(0.15), in: Capsule())
                        .foregroundStyle(.purple)
                }
                Spacer(minLength: 4)

                if pendingDecision != nil {
                    Button(l10n.approveAction, action: onApprove)
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.mini)
                    Button(l10n.denyAction, action: onDeny)
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.mini)
                } else if isHovered || isSelected {
                    Button {
                        onOpenWorkbench()
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(l10n.expandReview)

                    if item.landingPlan.canJump {
                        Button {
                            onJump()
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(l10n.goToTerminal)
                    }

                    if rec.status.isWaiting || rec.status.isReady {
                        Button {
                            onDismissOrSeen()
                        } label: {
                            Image(systemName: rec.status.isWaiting ? "xmark" : "checkmark")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(rec.status.isReady ? Color.accentColor : Color.secondary)
                        .help(rec.status.isWaiting ? l10n.dismissWait : l10n.markSeen)
                    }
                }
            }

            if let rowNotice {
                Text(rowNotice)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) {
            onOpenWorkbench()
        }
        .onTapGesture {
            onSelect()
        }
    }

    private var rowBackground: Color {
        if pendingDecision != nil {
            return Color.red.opacity(isSelected ? 0.14 : 0.08)
        }
        if isSelected {
            return Color.accentColor.opacity(0.12)
        }
        if isHovered {
            return Color.primary.opacity(0.05)
        }
        return Color.primary.opacity(0.02)
    }

    @ViewBuilder
    private func statusPill(_ status: SessionStatus) -> some View {
        let color: Color = switch status {
        case .waiting: .red
        case .ready(let o): o.failed ? .orange : .blue
        case .working: .green
        case .idle: .secondary
        }
        Text(l10n.statusBadge(status))
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func primarySignal(_ rec: SessionRecord) -> String? {
        switch rec.status {
        case .waiting(let w):
            return w.prompt.isEmpty ? l10n.waitLabel(w.kind) : w.prompt
        case .ready(let o):
            var parts: [String] = []
            if let diff = o.diffSummary, diff.hasChanges {
                parts.append(l10n.diffSummaryText(diff))
            }
            if let v = o.verification {
                parts.append(l10n.verificationLabel(v))
            }
            let first = TurnText.firstMeaningfulLine(o.summary, maxChars: 110)
            if parts.isEmpty {
                return first.isEmpty ? nil : first
            }
            return first.isEmpty ? parts.joined(separator: " · ") : "\(parts.joined(separator: " · ")) — \(first)"
        case .working(let w):
            if let step = w.recentSteps.last {
                return step.target.isEmpty ? step.tool : "\(step.tool): \(step.target)"
            }
            return w.currentTool ?? rec.currentPrompt
        case .idle:
            return rec.lastWords.isEmpty ? nil : TurnText.firstMeaningfulLine(rec.lastWords, maxChars: 100)
        }
    }

    private func primarySignalColor(_ rec: SessionRecord) -> Color {
        switch rec.status {
        case .waiting: return .primary
        case .ready(let o): return o.failed ? .orange : .primary.opacity(0.88)
        case .working: return .secondary
        case .idle: return .secondary
        }
    }
}

package func agentIconView(_ agent: AgentID, size: CGFloat) -> some View {
    Group {
        if let img = PulseResources.agentIcon(for: agent) {
            Image(nsImage: img)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .foregroundStyle(.primary)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: size * 0.85))
                .foregroundStyle(.secondary)
        }
    }
    .frame(width: size, height: size)
}
