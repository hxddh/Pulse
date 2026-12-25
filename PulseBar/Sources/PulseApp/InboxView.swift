import AppKit
import PulseKit
import SwiftUI

/// Dual-Mode Native Agent Inbox View:
/// - Compact Mode (420pt): fast glance + keyboard jump + one-click review expand.
/// - Expanded Review Split-View (880pt): equal inspection of every session on the left,
///   full Turn Brief (Markdown + Verification Pill + Embedded NSTextView Diff) on the right.
package struct InboxView: View {
    @Bindable var store: AppStore
    @State private var hoveredKey: SessionKey?
    @State private var selectedDiffFile: String?

    package var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let nowMs = Int64(context.date.timeIntervalSince1970 * 1000)
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    headerBar(nowMs: nowMs)
                    Divider().opacity(0.35)

                    if let banner = setupBannerText {
                        setupBanner(banner)
                        Divider().opacity(0.35)
                    }

                    if store.projection.items.isEmpty {
                        emptyState
                    } else if store.isExpanded {
                        HStack(spacing: 0) {
                            sessionList(nowMs: nowMs)
                                .frame(width: 280)
                            Divider().opacity(0.35)
                            detailPane(nowMs: nowMs)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        sessionList(nowMs: nowMs)
                    }

                    Divider().opacity(0.35)
                    footerBar
                }

                if let toast = store.toastMessage {
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.8), in: Capsule())
                        .padding(.bottom, 42)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: store.toastMessage)
        }
        .frame(
            width: store.isExpanded ? 880 : 420,
            height: store.isExpanded ? 540 : compactHeight
        )
    }

    private var compactHeight: CGFloat {
        if store.projection.items.isEmpty {
            return setupBannerText == nil ? 230 : 285
        }
        let rows = CGFloat(min(store.visibleItems.count, 7))
        let base: CGFloat = 104 + rows * 58 + (store.projection.quietCount > 0 ? 34 : 0)
        return min(520, max(210, base))
    }

    // MARK: - Header

    private func headerBar(nowMs: Int64) -> some View {
        let p = store.projection
        let l = store.l10n
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(l.headerTitle(waiting: p.waitingCount, ready: p.readyCount, failed: p.failedCount, working: p.workingCount))
                    .font(.system(size: 13.5, weight: .semibold))
                if let sub = l.headerSubtitle(waiting: p.waitingCount, ready: p.readyCount, working: p.workingCount) {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if store.settings.isQuiet(at: nowMs) {
                Button {
                    store.unmuteNotifications()
                } label: {
                    Label(l.relativeTime(sinceMs: nowMs, nowMs: store.settings.quietUntilMs), systemImage: "bell.slash.fill")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if p.readyCount > 1 {
                Button(l.markAllSeen) {
                    store.markAllSeen()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !p.items.isEmpty {
                Button {
                    store.toggleExpanded()
                } label: {
                    Image(systemName: store.isExpanded ? "sidebar.left" : "rectangle.split.2x1")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .help(store.isExpanded ? l.collapseReview : l.expandReview)
            }

            Button {
                store.togglePinned()
            } label: {
                Image(systemName: store.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11.5))
                    .foregroundStyle(store.isPinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(store.isPinned ? l.unpinPanel : l.pinPanel)

            Menu {
                if store.settings.isQuiet(at: nowMs) {
                    Button(l.unmute) { store.unmuteNotifications() }
                } else {
                    Button(l.mute30m) { store.muteNotifications(minutes: 30) }
                    Button(l.mute1h) { store.muteNotifications(minutes: 60) }
                }
                Divider()
                Button(l.settingsMenu) {
                    store.onClosePanel?()
                    store.onOpenSettings?(nil)
                }
                Button(l.quitMenu) {
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 22)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Setup Banner

    private var setupBannerText: String? {
        guard !store.settings.dismissedSetup else { return nil }
        let unconnected = store.connections.filter { $0.presentOnMac && $0.state == .notInstalled }
        guard !unconnected.isEmpty else { return nil }
        let names = unconnected.prefix(3).map(\.agent.shortName).joined(separator: "、")
        return store.l10n.isZh
            ? "检测到 \(names) 尚未连接 Hook"
            : "Detected \(unconnected.prefix(3).map(\.agent.shortName).joined(separator: ", ")) not connected"
    }

    private func setupBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.blue)
            Text(text)
                .font(.system(size: 11.5))
                .lineLimit(2)
            Spacer()
            Button(store.l10n.isZh ? "一键连接" : "Connect") {
                store.connectAllPresent()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isInstallingHooks)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    // MARK: - Session List (with ScrollViewReader!)

    private func sessionList(nowMs: Int64) -> some View {
        let active = store.projection.activeItems
        let quiet = store.projection.quietItems
        let showQuietDirectly = active.isEmpty

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(active) { item in
                        sessionRow(item, nowMs: nowMs)
                            .id(item.record.key)
                    }

                    if !quiet.isEmpty {
                        if !showQuietDirectly {
                            Button {
                                store.quietExpanded.toggle()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: store.quietExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(store.l10n.quietFoldLabel(quiet.count))
                                        .font(.system(size: 11.5, weight: .medium))
                                    Spacer()
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        if showQuietDirectly || store.quietExpanded {
                            ForEach(quiet) { item in
                                sessionRow(item, nowMs: nowMs)
                                    .id(item.record.key)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: store.selectedKey) { _, newKey in
                if let newKey {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newKey, anchor: .center)
                    }
                }
            }
        }
    }

    private func sessionRow(_ item: InboxItem, nowMs: Int64) -> some View {
        let isSelected = store.selectedItem?.record.key == item.record.key
        let isHovered = hoveredKey == item.record.key
        let record = item.record
        let l = store.l10n

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 9) {
                // Agent icon + status badge overlay
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if let img = PulseResources.agentIcon(for: record.agent) {
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 15, height: 15)
                                    .foregroundStyle(.primary)
                            }
                        }
                    StatusDotBadge(status: record.status)
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 6) {
                        Text(record.displayTitle)
                            .font(.system(size: 12.5, weight: (record.status.isWaiting || record.status.isReady) ? .semibold : .regular))
                            .foregroundStyle(record.status.isQuiet ? Color.secondary : Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(rowTimestamp(record, nowMs: nowMs))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    Text(rowSubtitle(item))
                        .font(.system(size: 11.5))
                        .foregroundStyle(isErrorStatus(record.status) ? Color.orange : Color.secondary)
                        .lineLimit(1)

                    if case .working(let w) = record.status, let plan = w.plan, plan.total > 0 {
                        ProgressView(value: Double(plan.done), total: Double(plan.total))
                            .progressViewStyle(.linear)
                            .controlSize(.mini)
                            .tint(.green)
                    }

                    if !item.sharedFolderAgents.isEmpty {
                        Text(l.sharedFolderNotice(item.sharedFolderAgents))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                    }

                    if let notice = store.rowNotice, notice.key == record.key {
                        Text(notice.text)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Compact inline preview strip for waiting / ready items when not expanded
            if !store.isExpanded && isSelected && (record.status.isWaiting || record.status.isReady) {
                HStack(spacing: 8) {
                    if case .ready(let o) = record.status {
                        if let v = o.verification {
                            verificationPill(v)
                        }
                        if let diff = o.diffSummary, diff.hasChanges {
                            Text("+\(diff.additions) −\(diff.deletions)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(l.expandReview) {
                        store.select(record.key, expand: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    if item.landingPlan.canJump {
                        Button(primaryJumpLabel(item)) {
                            store.jumpToSession(item)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                }
                .padding(.top, 2)
                .padding(.leading, 37)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.32) : Color.clear, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            hoveredKey = inside ? record.key : (hoveredKey == record.key ? nil : hoveredKey)
        }
        .onTapGesture(count: 2) {
            if item.landingPlan.canJump {
                store.jumpToSession(item)
            }
        }
        .onTapGesture(count: 1) {
            selectedDiffFile = nil
            // Clicking any ready/waiting item in compact mode opens it directly in Split-View review!
            if !store.isExpanded && (record.status.isReady || record.status.isWaiting) {
                store.select(record.key, expand: true)
            } else {
                store.select(record.key)
            }
        }
        .contextMenu {
            if item.landingPlan.canJump {
                Button(primaryJumpLabel(item)) { store.jumpToSession(item) }
            }
            if record.status.isWaiting {
                Button(l.dismissWait) { store.dismissOrMarkSeen(record.key) }
            } else if record.status.isReady {
                Button(l.markSeen) { store.dismissOrMarkSeen(record.key) }
            }
            Button(l.copyText) {
                store.select(record.key)
                store.copySelectedText()
            }
        }
    }

    // MARK: - Split-View Turn Brief Detail Pane

    private func detailPane(nowMs: Int64) -> some View {
        let l = store.l10n
        return Group {
            if let item = store.selectedItem {
                let record = item.record
                VStack(spacing: 0) {
                    // Detail header
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(record.displayTitle)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(2)
                            Spacer()
                            Text(rowTimestamp(record, nowMs: nowMs))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }

                        HStack(spacing: 6) {
                            Text(record.agent.displayName)
                                .font(.system(size: 11, weight: .medium))
                            if let project = record.projectName {
                                Text("·")
                                Text(project)
                            }
                            if let branch = record.branch {
                                Text("(\(branch))")
                                    .font(.system(size: 11, design: .monospaced))
                            }
                            if record.landing.attachID != nil {
                                Text(l.isZh ? "· 后台" : "· background")
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                        // Metadata pills row: Verification + Duration + Diff + Auto-denied
                        if case .ready(let outcome) = record.status {
                            HStack(spacing: 8) {
                                if let v = outcome.verification {
                                    verificationPill(v)
                                }
                                if let dur = outcome.durationMs.flatMap(l.durationText) {
                                    metaChip(dur, icon: "clock")
                                }
                                if let diff = outcome.diffSummary {
                                    metaChip(l.diffSummaryText(diff), icon: "doc.text.magnifyingglass")
                                }
                                if outcome.deniedCount > 0 {
                                    metaChip(l.isZh ? "自动拦截 \(outcome.deniedCount) 次" : "\(outcome.deniedCount) auto-denied", icon: "hand.raised")
                                }
                                if outcome.hasBackgroundWork {
                                    metaChip(l.isZh ? "有后台任务" : "Background tasks", icon: "gearshape.2")
                                }
                            }
                        }

                        // Summary / Diff segmented control
                        if let diff = store.selectedDiff, diff.summary.hasChanges {
                            Picker("", selection: $store.activeTab) {
                                Text(l.summaryTab).tag(DetailTab.summary)
                                Text("\(l.diffTab) (\(diff.files.count))").tag(DetailTab.diff)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    Divider().opacity(0.35)

                    // Detail content body
                    if store.activeTab == .diff, let diff = store.selectedDiff, diff.summary.hasChanges {
                        diffContentView(diff)
                    } else {
                        summaryContentView(item)
                    }

                    Divider().opacity(0.35)

                    // Unified bottom action bar
                    HStack(spacing: 8) {
                        if item.landingPlan.canJump {
                            Button {
                                store.jumpToSession(item)
                            } label: {
                                Label(primaryJumpLabel(item) + " ↩", systemImage: item.landingPlan.attachCommand != nil ? "doc.on.clipboard" : "arrow.up.forward.app")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        }

                        if record.status.isWaiting {
                            Button("\(l.dismissWait) ⌘D") {
                                store.dismissOrMarkSeen(record.key)
                            }
                            .buttonStyle(.bordered)
                        } else if record.status.isReady {
                            Button("\(l.markSeen) ⌘D") {
                                store.dismissOrMarkSeen(record.key)
                            }
                            .buttonStyle(.bordered)
                        }

                        Spacer()

                        Button {
                            store.copySelectedText()
                        } label: {
                            Label("\(l.copyText) ⌘C", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            } else {
                emptyState
            }
        }
    }

    private func summaryContentView(_ item: InboxItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch item.record.status {
                case .waiting(let w):
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                        Text(store.l10n.waitLabel(w.kind))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.red)
                    }
                    Text(w.prompt.isEmpty ? store.l10n.waitLabel(w.kind) : w.prompt)
                        .font(.system(size: 12.5, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                case .ready(let o):
                    if !o.summary.isEmpty {
                        MarkdownMessageView(text: o.summary, isError: o.failed)
                    } else {
                        Text(o.failed ? (store.l10n.isZh ? "回合以错误结束（未提供错误详情）" : "Turn ended with an error.") : (store.l10n.isZh ? "回合已完成。" : "Turn completed."))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    if let diff = o.diffSummary, !diff.sharedWith.isEmpty {
                        Label(
                            store.l10n.isZh
                                ? "\(diff.sharedWith.joined(separator: "、")) 也在这个文件夹里干活，改动里可能包含它的修改"
                                : "\(diff.sharedWith.joined(separator: ", ")) also worked in this folder; diff may include its edits",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                    }

                case .working(let w):
                    VStack(alignment: .leading, spacing: 8) {
                        if let tool = w.currentTool {
                            Text("\(tool)\(w.currentTarget.map { $0.isEmpty ? "" : " · \($0)" } ?? "")")
                                .font(.system(size: 12.5, design: .monospaced))
                                .textSelection(.enabled)
                        } else {
                            Text(store.l10n.statusBadge(item.record.status))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                        if let plan = w.plan {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.l10n.isZh ? "计划进度：\(plan.done) / \(plan.total)\(plan.activeStep.map { " · \($0)" } ?? "")" : "Plan: \(plan.done) / \(plan.total)\(plan.activeStep.map { " · \($0)" } ?? "")")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                ProgressView(value: Double(plan.done), total: Double(max(1, plan.total)))
                                    .tint(.green)
                            }
                        }
                    }

                case .idle:
                    if !item.record.lastWords.isEmpty {
                        MarkdownMessageView(text: item.record.lastWords, isError: false)
                    } else {
                        Text(store.l10n.statusBadge(item.record.status))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    private func diffContentView(_ diff: TurnDiff) -> some View {
        VStack(spacing: 0) {
            // File filter pills bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    fileFilterPill(label: store.l10n.isZh ? "全部 (\(diff.files.count))" : "All (\(diff.files.count))", path: nil)
                    ForEach(diff.files) { file in
                        let short = URL(fileURLWithPath: file.path).lastPathComponent
                        fileFilterPill(label: "\(short) +\(file.additions) −\(file.deletions)", path: file.path)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            Divider().opacity(0.3)

            NativeDiffView(patch: diff.unifiedPatch, selectedFile: selectedDiffFile)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if diff.truncated {
                Text(store.l10n.isZh ? "改动过大，已截断至 256 KiB" : "Diff truncated at 256 KiB")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
        }
    }

    private func fileFilterPill(label: String, path: String?) -> some View {
        let active = selectedDiffFile == path
        return Button {
            selectedDiffFile = path
        } label: {
            Text(label)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer & Empty State

    private var footerBar: some View {
        HStack {
            Button {
                store.onClosePanel?()
                store.onOpenSettings?(nil)
            } label: {
                Text("\(store.l10n.settingsMenu)  ⌘,")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            Spacer()

            if !store.projection.items.isEmpty {
                Text(store.l10n.isZh ? "Space 审阅 · ↩ 跳转 · ⌘D 验收" : "Space Review · ↩ Jump · ⌘D Done")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(store.l10n.emptyTitle, systemImage: "sparkles.rectangle.stack")
                .font(.system(size: 13.5, weight: .medium))
        } description: {
            Text(store.l10n.emptySubtitle)
                .font(.system(size: 11.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }

    // MARK: - Visual Chips & Helpers

    private func verificationPill(_ signal: VerificationSignal) -> some View {
        HStack(spacing: 4) {
            Image(systemName: signal.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 10))
            Text(store.l10n.verificationLabel(signal))
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(signal.passed ? Color.green : Color.red)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background((signal.passed ? Color.green : Color.red).opacity(0.12), in: Capsule())
    }

    private func metaChip(_ text: String, icon: String) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 9.5))
            Text(text)
                .font(.system(size: 10.5))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private func rowTimestamp(_ record: SessionRecord, nowMs: Int64) -> String {
        let ref: Int64
        switch record.status {
        case .waiting(let w): ref = w.raisedAtMs
        case .ready(let o): ref = o.endedAtMs
        case .working(let w): ref = w.startedAtMs
        case .idle: ref = record.lastEventMs
        }
        return store.l10n.relativeTime(sinceMs: ref, nowMs: nowMs)
    }

    private func rowSubtitle(_ item: InboxItem) -> String {
        let record = item.record
        let l = store.l10n
        let prefix = [record.projectName, record.branch.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let detail: String
        switch record.status {
        case .waiting(let w):
            detail = w.prompt.isEmpty ? l.waitLabel(w.kind) : w.prompt
        case .ready(let o):
            let line = TurnText.firstMeaningfulLine(o.summary, maxChars: 90)
            detail = line.isEmpty ? l.statusBadge(record.status) : line
        case .working(let w):
            if let plan = w.plan, plan.total > 0 {
                detail = l.isZh
                    ? "第 \(plan.done)/\(plan.total) 项\(plan.activeStep.map { " · \($0)" } ?? "")"
                    : "\(plan.done)/\(plan.total)\(plan.activeStep.map { " · \($0)" } ?? "")"
            } else if let tool = w.currentTool {
                detail = "\(tool)\(w.currentTarget.map { $0.isEmpty ? "" : " · \($0)" } ?? "")"
            } else {
                detail = l.statusBadge(record.status)
            }
        case .idle:
            detail = l.statusBadge(record.status)
        }
        return prefix.isEmpty ? detail : "\(prefix) · \(detail)"
    }

    private func primaryJumpLabel(_ item: InboxItem) -> String {
        if item.landingPlan.attachCommand != nil { return store.l10n.copyAttach }
        return item.landingPlan.precision == .exact ? store.l10n.goToTerminal : store.l10n.openApp
    }

    private func isErrorStatus(_ status: SessionStatus) -> Bool {
        if case .ready(let o) = status { return o.failed }
        return false
    }
}
