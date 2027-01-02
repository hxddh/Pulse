import AppKit
import PulseKit
import SwiftUI

/// The 420 pt popover inside `NSGlassEffectView`, for a glance: what finished and how it came out, what waits,
/// and a way to the terminal or the review window. No glass of its own on that glass, and no lines: space divides it.
package struct InboxView: View {
    @Bindable var store: AppStore
    @FocusState private var searchFocused: Bool

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            if store.isFiltering || store.isPopoverSearching { searchField }
            if offersSetup { setupBanner }
            if store.projection.items.isEmpty && store.popoverHistory.isEmpty && !store.isPopoverSearching {
                ContentUnavailableView {
                    Label { Text(store.l10n.emptyTitle).font(.headline) } icon: { Image(systemName: "moon.zzz") }
                } description: {
                    Text(store.l10n.emptySubtitle)
                }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
            } else {
                sessions
            }
        }
        .frame(width: 420)
        .overlay(alignment: .bottom) {
            if let text = store.toastMessage {
                Toast(store: store, text: text)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        let l = store.l10n, now = store.projection
        return HStack(spacing: 2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l.headerTitle(waiting: now.waitingCount, ready: now.readyCount, failed: now.failedCount, working: now.workingCount))
                    .font(.title3.weight(.semibold))
                if let more = l.headerSubtitle(waiting: now.waitingCount, ready: now.readyCount, working: now.workingCount) {
                    Text(more)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button(l.searchHelp, systemImage: "magnifyingglass") {
                if store.isFiltering || store.isPopoverSearching { store.clearPopoverFilter() } else { store.isFiltering = true }
            }
            .help(l.searchHelp)
            Button(l.openWorkbench, systemImage: "arrow.up.forward.app") { store.openInWorkbench(key: store.popoverItem?.record.key) }
                .help(l.openWorkbench)
            Menu {
                if now.readyCount > 1 { Button(l.markAllSeen, systemImage: "checkmark.circle") { store.markAllSeen() } }
                Toggle(l.pinPanel, systemImage: "pin", isOn: Binding(get: { store.isPinned }, set: { _ in store.togglePinned() }))
                Divider()
                Button(l.settingsMenu, systemImage: "gearshape") {
                    if !store.isPinned { store.onClosePanel?(false) }
                    store.onOpenSettings?(nil)
                }
            } label: {
                Label(l.moreMenu, systemImage: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(l.moreMenu)
        }
        .buttonStyle(QuietButtonStyle())
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(store.l10n.filterPlaceholder, text: $store.popoverFilterText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if store.isPopoverSearching {
                Button(store.l10n.cancel, systemImage: "xmark.circle.fill") { store.clearPopoverFilter() }
                    .buttonStyle(.plain)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .tertiarySystemFill), in: Capsule())
        .padding(.horizontal, 14)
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
        let found = store.connections.filter(\.presentOnMac).map(\.agent)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 6) { ForEach(found.prefix(4), id: \.self) { AgentTile(agent: $0, size: 26, l10n: l) } }
                VStack(alignment: .leading, spacing: 1) {
                    Text(l.setupTitle).fontWeight(.semibold)
                    Text(found.map(\.shortName).joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if found.contains(.codex) {
                Text(l.codexTrustHint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(l.notNow) { store.dismissSetupBanner() }
                Button(l.connectAll) { store.connectAllPresent() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isInstallingHooks)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Sessions

    private var sessions: some View {
        let l = store.l10n
        let history = store.popoverHistory.prefix(12)
        return ScrollViewReader { scroll in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if store.popoverMainItems.isEmpty && history.isEmpty {
                        Text(l.noMatches)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                    }
                    ForEach(store.popoverMainItems) { row($0) }
                    if !store.popoverQuietItems.isEmpty {
                        fold(l.quietFoldLabel(store.popoverQuietItems.count), isOpen: $store.quietExpanded)
                        if store.quietExpanded { ForEach(store.popoverQuietItems) { row($0) } }
                    }
                    if !history.isEmpty {
                        if !store.isPopoverSearching { fold(l.historyTitle, isOpen: $store.reviewedExpanded) }
                        if store.isPopoverSearching || store.reviewedExpanded {
                            ForEach(history) { turn in HistoryRow(store: store, turn: turn) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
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
                Text(title).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isOpen.wrappedValue ? 90 : 0))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen.wrappedValue ? store.l10n.expanded : store.l10n.collapsed)
    }
}

// MARK: - Rows

/// Title, what it came to, then the facts. The badge on the icon alone says the state.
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
            HStack(alignment: .top, spacing: 12) {
                AgentTile(agent: record.agent, status: record.status, l10n: l)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(record.displayTitle)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        TimeAgo(sinceMs: record.lastEventMs, l10n: l)
                            .opacity(isHovered ? 0 : 1)
                    }
                    if let headline = headline(of: record) {
                        Text(headline)
                            .foregroundStyle(record.status.isWaiting || record.status.isReady ? .primary : .secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    FactsLine(agent: record.agent, project: record.projectName, branch: record.branch,
                              outcome: record.status.outcome, lead: record.status.wait.map { l.waitLabel($0.kind) }, l10n: l)
                        .padding(.top, 1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if isHovered { actions.padding(5) }
        }
        .onHover { isHovered = $0 }
        .contextMenu { SessionMenu(store: store, item: item) }
    }

    private var fill: Color {
        isSelected ? Color(nsColor: .tertiarySystemFill) : (isHovered ? Color(nsColor: .quaternarySystemFill) : .clear)
    }

    private var actions: some View {
        let l = store.l10n, status = item.record.status
        return HStack(spacing: 2) {
            if item.landingPlan.canJump {
                action(item.landingPlan.attachCommand == nil ? l.goToTerminalHelp : l.copyAttach, "terminal") { store.jumpToSession(item) }
            }
            if status.isWaiting || status.isReady {
                action(status.isWaiting ? l.dismissHelp : l.markSeenHelp, status.isWaiting ? "xmark" : "checkmark") {
                    store.dismissOrMarkSeen(item.record.key)
                }
            }
        }
    }

    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: perform)
            .buttonStyle(QuietButtonStyle(size: 24))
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
                .keyboardShortcut(.return, modifiers: [])
        }
        if status.isWaiting || status.isReady {
            Button(status.isWaiting ? l.dismissWait : l.markSeen) { store.dismissOrMarkSeen(item.record.key) }
                .keyboardShortcut("d")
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
            HStack(spacing: 12) {
                agentIconView(turn.agent, size: 14)
                    .foregroundStyle(.secondary)
                    .frame(width: 30)
                    .accessibilityLabel(turn.agent.displayName)
                Text(turn.title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                TimeAgo(sinceMs: turn.outcome.endedAtMs, l10n: store.l10n)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isHovered ? Color(nsColor: .quaternarySystemFill) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { Button(store.l10n.restoreToInbox) { store.restoreReviewedTurn(turn) } }
    }
}
