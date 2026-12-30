import AppKit
import PulseKit
import SwiftUI

/// The 420 pt popover inside `NSGlassEffectView`, for a glance: what finished and how it came out, what waits,
/// and a way to the terminal or the review window. No glass of its own on that glass.
package struct InboxView: View {
    @Bindable var store: AppStore
    @FocusState private var searchFocused: Bool

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            if store.isFiltering || store.isSearching { searchField }
            Divider()
            if offersSetup {
                setupBanner
                Divider()
            }
            if store.projection.items.isEmpty && store.historyTurns.isEmpty && !store.isSearching {
                emptyState
            } else {
                sessions
            }
            if store.popoverItem != nil || store.toastMessage != nil {
                Divider()
                footer
            }
        }
        .frame(width: 420)
    }

    // MARK: - Header

    private var header: some View {
        let l = store.l10n, now = store.projection
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(l.headerTitle(waiting: now.waitingCount, ready: now.readyCount, failed: now.failedCount, working: now.workingCount))
                    .font(.headline)
                if let more = l.headerSubtitle(waiting: now.waitingCount, ready: now.readyCount, working: now.workingCount) {
                    Text(more)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            headerButton(l.openWorkbench, "macwindow") { store.openInWorkbench(key: store.popoverItem?.record.key) }
            headerButton(l.searchHelp, "magnifyingglass", on: store.isFiltering || store.isSearching) {
                if store.isFiltering || store.isSearching { store.clearFilter() } else { store.isFiltering = true }
            }
            headerButton(store.isPinned ? l.unpinPanel : l.pinPanel, store.isPinned ? "pin.fill" : "pin", on: store.isPinned) {
                store.togglePinned()
            }
            headerButton(l.settingsMenu, "gearshape") {
                if !store.isPinned { store.onClosePanel?(false) }
                store.onOpenSettings?(nil)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
    }

    private func headerButton(_ title: String, _ symbol: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(store.l10n.filterPlaceholder, text: $store.filterText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        // Focus asked for before the field is in its window is refused, and the refusal would end the search.
        .onAppear { Task { searchFocused = true } }
        .onChange(of: store.isFiltering) { _, active in if active { searchFocused = true } }
        .onChange(of: searchFocused) { _, focused in store.isFiltering = focused }
    }

    // MARK: - First Run

    private var offersSetup: Bool {
        !store.settings.dismissedSetup
            && store.connections.contains(where: \.presentOnMac)
            && !store.connections.contains { $0.state == .installed || $0.state.isNeedsUpdate }
    }

    private var setupBanner: some View {
        let l = store.l10n
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l.setupTitle).font(.callout.weight(.semibold))
                Text(store.connections.filter(\.presentOnMac).map(\.agent.shortName).joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(l.notNow) { store.dismissSetupBanner() }
                .buttonStyle(.borderless)
            Button(l.connectAll) { store.connectAllPresent() }
                .buttonStyle(.borderedProminent)
                .disabled(store.isInstallingHooks)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Sessions

    private var sessions: some View {
        let l = store.l10n
        let history = store.historyTurns.prefix(12)
        return ScrollViewReader { scroll in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.mainItems.isEmpty && history.isEmpty {
                        Text(l.noMatches)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    }
                    ForEach(store.mainItems) { row($0) }
                    if !store.foldedQuietItems.isEmpty {
                        fold(l.quietFoldLabel(store.foldedQuietItems.count), isOpen: $store.quietExpanded)
                        if store.quietExpanded { ForEach(store.foldedQuietItems) { row($0) } }
                    }
                    if !history.isEmpty {
                        if !store.isSearching { fold(l.historyTitle, isOpen: $store.reviewedExpanded) }
                        if store.isSearching || store.reviewedExpanded {
                            ForEach(history) { turn in HistoryRow(store: store, turn: turn) }
                        }
                    }
                }
                .padding(8)
            }
            .onChange(of: store.popoverKey) { _, key in if let key { scroll.scrollTo(key) } }
        }
        .frame(maxHeight: 430)
    }

    private func row(_ item: InboxItem) -> some View {
        SessionRow(store: store, item: item, isSelected: item.record.key == store.popoverItem?.record.key)
            .id(item.record.key)
    }

    private func fold(_ title: String, isOpen: Binding<Bool>) -> some View {
        Button {
            isOpen.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isOpen.wrappedValue ? 90 : 0))
                    .frame(width: 10)
                Text(title).font(.subheadline.weight(.medium))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen.wrappedValue ? store.l10n.expanded : store.l10n.collapsed)
    }

    // MARK: - Nothing Yet & Footer

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(store.l10n.emptyTitle).font(.headline)
            Text(store.l10n.emptySubtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        let l = store.l10n
        return Group {
            if let toast = store.toastMessage {
                ToastBar(store: store, text: toast)
            } else {
                HStack {
                    Text(l.popoverKeys)
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if store.projection.readyCount > 1 {
                        Button(l.markAllSeen) { store.markAllSeen() }
                            .buttonStyle(.borderless)
                            .font(.subheadline)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }
}

// MARK: - Rows

/// Title, what it came to, then the facts. The dot alone says the state.
private struct SessionRow: View {
    let store: AppStore
    let item: InboxItem
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        let record = item.record, l = store.l10n
        Button {
            store.openInWorkbench(key: record.key)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                StatusDotBadge(status: record.status, l10n: l)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(record.displayTitle)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        TimeAgo(sinceMs: record.lastEventMs, l10n: l)
                            .opacity(isHovered ? 0 : 1)
                    }
                    if let headline = headline(of: record) {
                        Text(headline)
                            .font(.callout)
                            .foregroundStyle(record.status.isWaiting || record.status.isReady ? .primary : .secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    FactsLine(agent: record.agent, project: record.projectName, branch: record.branch,
                              outcome: record.status.outcome, lead: record.status.wait.map { l.waitLabel($0.kind) }, l10n: l)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if isHovered { actions.padding(6) }
        }
        .onHover { isHovered = $0 }
        .contextMenu { SessionMenu(store: store, item: item) }
    }

    private var fill: Color {
        isSelected ? Color.accentColor.opacity(0.14) : (isHovered ? Color.primary.opacity(0.06) : .clear)
    }

    private var actions: some View {
        let l = store.l10n, status = item.record.status
        return HStack(spacing: 2) {
            if item.landingPlan.canJump {
                action(item.landingPlan.attachCommand == nil ? l.goToTerminal : l.copyAttach, "terminal") { store.jumpToSession(item) }
            }
            if status.isWaiting || status.isReady {
                action(status.isWaiting ? l.dismissWait : l.markSeen, status.isWaiting ? "xmark" : "checkmark") {
                    store.dismissOrMarkSeen(item.record.key)
                }
            }
        }
    }

    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.callout)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(title)
    }
}

/// What can be done with a session, wherever it is listed.
struct SessionMenu: View {
    let store: AppStore
    let item: InboxItem

    var body: some View {
        let l = store.l10n, status = item.record.status
        if item.landingPlan.canJump {
            Button(item.landingPlan.attachCommand == nil ? l.goToTerminal : l.copyAttach) { store.jumpToSession(item) }
        }
        if status.isWaiting || status.isReady {
            Button(status.isWaiting ? l.dismissWait : l.markSeen) { store.dismissOrMarkSeen(item.record.key) }
        }
        if store.canArchive(item.record.key) {
            Divider()
            Button(l.archiveSessionAction) { store.archiveSession(item.record.key) }
        }
    }
}

private struct HistoryRow: View {
    let store: AppStore
    let turn: ReviewedTurn
    @State private var isHovered = false

    var body: some View {
        Button {
            store.openReviewedInWorkbench(turn)
        } label: {
            HStack(spacing: 8) {
                agentIconView(turn.agent, size: 11)
                    .foregroundStyle(.secondary)
                Text(turn.title)
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 4)
                TimeAgo(sinceMs: turn.outcome.endedAtMs, l10n: store.l10n)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isHovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { Button(store.l10n.restoreToInbox) { store.restoreReviewedTurn(turn) } }
    }
}
