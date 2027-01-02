import AppKit
import PulseKit
import SwiftUI

/// The review window: sessions and 14 days of history on the left; on the right what one turn came to,
/// and what it changed. It only reads.
package struct WorkbenchView: View {
    @Bindable var store: AppStore

    package init(store: AppStore) {
        self.store = store
    }

    /// What the page is about: a turn from history, or the session chosen in the list.
    private var page: TurnPage? {
        store.selectedReviewed.map { TurnPage($0) } ?? store.selectedItem.map { TurnPage($0) }
    }

    package var body: some View {
        let page = page
        NavigationSplitView {
            WorkbenchSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 250, ideal: 300, max: 400)
        } detail: {
            // The window decides the size, never the page: without the zeros, a page taller than the window at its
            // narrowest is centered in it, and its title slides under the toolbar.
            detail(page)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .bottom) { toast }
                .navigationTitle(page.map { $0.project ?? $0.agent.displayName } ?? "Pulse")
                .navigationSubtitle(page?.branch ?? "")
                .toolbar { toolbarItems(page) }
        }
    }

    @ViewBuilder
    private func detail(_ page: TurnPage?) -> some View {
        if let page {
            TurnView(store: store, page: page).id(page.id)
        } else {
            ContentUnavailableView(store.l10n.emptyTitle, systemImage: "moon.zzz", description: Text(store.l10n.emptySubtitle))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Toolbar: which page, what to do with it, and the rest in one menu

    @ToolbarContentBuilder
    private func toolbarItems(_ page: TurnPage?) -> some ToolbarContent {
        let l = store.l10n
        if page != nil {
            ToolbarItem(placement: .principal) {
                Picker(l.pageLabel, selection: $store.activeTab) {
                    Text(l.summaryTab).tag(DetailTab.summary)
                    Text(changesTitle).tag(DetailTab.diff)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let turn = page?.reviewed {
                Button(l.restoreToInbox) { store.restoreReviewedTurn(turn) }
            } else if let page, let item = page.item {
                actions(page, item)
            }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) { more(page) }
    }

    /// The one that ends this page is said in words and stands out: answering a wait, or having seen a result.
    /// The other is a symbol, so both stay in sight in the smallest window.
    @ViewBuilder
    private func actions(_ page: TurnPage, _ item: InboxItem) -> some View {
        let l = store.l10n, attaches = item.landingPlan.attachCommand != nil
        if page.status.isWaiting {
            Button(l.dismissWait, systemImage: "xmark") { store.dismissOrMarkSeen(item.record.key) }
                .help(l.dismissHelp)
            if item.landingPlan.canJump {
                Button(attaches ? l.copyAttach : l.goToTerminal) { store.jumpToSession(item) }
                    .buttonStyle(.borderedProminent)
                    .help(attaches ? l.copyAttach : l.goToTerminalHelp)
            }
        } else {
            if item.landingPlan.canJump {
                Button(attaches ? l.copyAttach : l.goToTerminal, systemImage: "terminal") { store.jumpToSession(item) }
                    .help(attaches ? l.copyAttach : l.goToTerminalHelp)
            }
            if page.status.isReady {
                Button(l.markSeen) { store.dismissOrMarkSeen(item.record.key) }
                    .buttonStyle(.borderedProminent)
                    .help(l.markSeenHelp)
            }
        }
    }

    private func more(_ page: TurnPage?) -> some View {
        let l = store.l10n
        return Menu(l.moreMenu, systemImage: "ellipsis") {
            if page != nil {
                Button(l.copyText, systemImage: "doc.on.doc") { store.copyText() }
                if let file = store.selectedDiff?.fileShown(store.selectedDiffFile) {
                    Button(l.openInEditor, systemImage: "arrow.up.forward.app") { store.openDiffFileInEditor(file) }
                }
            }
            if store.projection.readyCount > 1 {
                Button(l.markAllSeen, systemImage: "checkmark.circle") { store.markAllSeen() }
            }
            Divider()
            Toggle(l.groupByProjectLabel, systemImage: "folder", isOn: Binding(
                get: { store.settings.groupByProject },
                set: { on in store.updateSetting { $0.groupByProject = on } }
            ))
            Toggle(l.pinPanel, systemImage: "pin", isOn: Binding(
                get: { store.workbenchPinned },
                set: { _ in store.toggleWorkbenchPinned() }
            ))
            Divider()
            Button(l.settingsMenu, systemImage: "gearshape") { store.onOpenSettings?(nil) }
        }
        .menuIndicator(.hidden)
        .help(l.moreMenu)
    }

    private var changesTitle: String {
        guard let summary = store.selectedDiff?.summary, summary.fileCount > 0 else { return store.l10n.diffTab }
        return "\(store.l10n.diffTab) \(summary.fileCount)"
    }

    @ViewBuilder
    private var toast: some View {
        if let text = store.toastMessage {
            Toast(store: store, text: text)
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
        }
    }
}

private extension TurnDiff {
    /// The one file on screen, if it is still there to open.
    func fileShown(_ selected: String?) -> String? {
        let path = selected ?? (files.count == 1 ? files[0].path : nil)
        return files.first { $0.path == path && !$0.isDeleted }?.path
    }
}

// MARK: - List

/// Live sessions, then the quiet ones, then what was already seen — one list, one search, the arrow keys.
package struct WorkbenchSidebar: View {
    @Bindable var store: AppStore
    @FocusState private var searchFocused: Bool

    package init(store: AppStore) {
        self.store = store
    }

    package var body: some View {
        let l = store.l10n
        ScrollViewReader { scroll in
            List(selection: Binding(get: { store.selectedEntry }, set: { if let entry = $0 { store.select(entry) } })) {
                if store.settings.groupByProject {
                    ForEach(store.projectGroups) { group in
                        Section(group.name) { ForEach(group.items) { live($0) } }
                    }
                } else if !store.mainItems.isEmpty {
                    Section { ForEach(store.mainItems) { live($0) } }
                }
                if !store.foldedQuietItems.isEmpty {
                    Section(l.quietFoldLabel(store.foldedQuietItems.count), isExpanded: $store.quietExpanded) {
                        ForEach(store.foldedQuietItems) { live($0) }
                    }
                }
                if !store.historyTurns.isEmpty {
                    Section(l.historyTitle, isExpanded: Binding(
                        get: { store.windowHistoryExpanded || store.isSearching },
                        set: { store.windowHistoryExpanded = $0 }
                    )) {
                        ForEach(store.historyTurns) { reviewed($0) }
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: store.selectedEntry) { _, entry in if let entry { scroll.scrollTo(entry) } }
        }
        .overlay {
            if store.isSearching && store.mainItems.isEmpty && store.historyTurns.isEmpty {
                Text(l.noMatches)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .searchable(text: $store.filterText, placement: .sidebar, prompt: l.filterPlaceholder)
        .searchFocused($searchFocused)
        .onChange(of: store.isWindowFiltering) { _, active in searchFocused = active }
        .onChange(of: searchFocused) { _, focused in store.isWindowFiltering = focused }
    }

    private func live(_ item: InboxItem) -> some View {
        let record = item.record
        return HStack(spacing: 10) {
            AgentTile(agent: record.agent, status: record.status, size: 28, l10n: store.l10n)
            VStack(alignment: .leading, spacing: 2) {
                rowTitle(record.displayTitle, ms: record.lastEventMs)
                FactsLine(agent: record.agent, project: record.projectName, branch: record.branch,
                          outcome: record.status.outcome, l10n: store.l10n)
            }
        }
        .padding(.vertical, 5)
        .contextMenu { SessionMenu(store: store, item: item) }
        .tag(AppStore.ListEntry.live(record.key))
        .id(AppStore.ListEntry.live(record.key))
    }

    private func reviewed(_ turn: ReviewedTurn) -> some View {
        HStack(spacing: 10) {
            AgentTile(agent: turn.agent, size: 28, l10n: store.l10n)
            VStack(alignment: .leading, spacing: 2) {
                rowTitle(turn.title, ms: turn.outcome.endedAtMs)
                FactsLine(agent: turn.agent, project: turn.projectName, branch: turn.branch, outcome: turn.outcome, l10n: store.l10n)
            }
        }
        .padding(.vertical, 5)
        .contextMenu { Button(store.l10n.restoreToInbox) { store.restoreReviewedTurn(turn) } }
        .tag(AppStore.ListEntry.reviewed(turn.id))
        .id(AppStore.ListEntry.reviewed(turn.id))
    }

    private func rowTitle(_ title: String, ms: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // A color of its own: a sidebar fades its text when the window is behind, below the facts under it.
            Text(title)
                .fontWeight(.medium)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            TimeAgo(sinceMs: ms, l10n: store.l10n)
        }
    }
}

// MARK: - One Turn

/// A session as it stands, or one turn from history: the same page either way.
private struct TurnPage {
    let title: String
    let agent: AgentID
    let project: String?
    let branch: String?
    let prompt: String?
    let status: SessionStatus
    let lastWords: String
    let sharedFolderAgents: [String]
    let item: InboxItem?
    let reviewed: ReviewedTurn?

    var id: String { reviewed.map { "seen \($0.id)" } ?? "live \(item?.record.key.shortDigest ?? "")" }

    init(_ item: InboxItem) {
        let record = item.record
        title = record.displayTitle
        agent = record.agent
        project = record.projectName
        branch = record.branch
        prompt = record.status.outcome?.prompt ?? record.currentPrompt
        status = record.status
        lastWords = record.lastWords
        sharedFolderAgents = item.sharedFolderAgents
        self.item = item
        reviewed = nil
    }

    init(_ turn: ReviewedTurn) {
        title = turn.title
        agent = turn.agent
        project = turn.projectName
        branch = turn.branch
        prompt = turn.outcome.prompt
        status = .ready(turn.outcome)
        lastWords = ""
        sharedFolderAgents = []
        item = nil
        reviewed = turn
    }

    /// The instruction, when it says more than the title does.
    var longerPrompt: String? {
        guard let prompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty, prompt != title else { return nil }
        return prompt
    }

    var steps: [TurnStep] {
        switch status {
        case .working(let work): work.recentSteps
        case .ready(let outcome): outcome.steps
        default: []
        }
    }
}

private struct TurnView: View {
    @Bindable var store: AppStore
    let page: TurnPage
    @State private var stepsOverride: Bool?

    /// Long lines are hard to read; the page keeps to this however wide the window.
    private static let textWidth: CGFloat = 660
    private static let filesListed = 8

    var body: some View {
        switch store.activeTab {
        case .summary: brief
        case .diff: ChangesView(store: store)
        }
    }

    private var header: some View {
        let l = store.l10n, outcome = page.status.outcome
        return VStack(alignment: .leading, spacing: 8) {
            Text(page.title)
                .font(.title2.weight(.semibold))
                .lineLimit(3)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                agentIconView(page.agent, size: 13).accessibilityHidden(true)
                Text([page.agent.displayName, outcome?.durationMs.flatMap(l.durationText)].compactMap(\.self).joined(separator: " · "))
                if let check = outcome?.verification {
                    Text("·").accessibilityHidden(true)
                    CheckLabel(check: check, l10n: l)
                } else if case .working(let work) = page.status {
                    Text("·").accessibilityHidden(true)
                    TimeAgo(sinceMs: work.startedAtMs, l10n: l)
                }
            }
            .lineLimit(1)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Brief: what it came to, what it changed, then how it got there

    private var brief: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 28) {
                header
                outcome
                if let check = page.status.outcome?.verification, check.status == .failed, let excerpt = check.errorExcerpt, !excerpt.isEmpty {
                    section(store.l10n.failedCheckTitle(check.command)) {
                        Text(excerpt)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card(.red.opacity(0.08))
                    }
                }
                changes
                commits
                if let prompt = page.longerPrompt {
                    section(store.l10n.currentPromptTitle) {
                        Text(prompt)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                steps
            }
            .frame(maxWidth: Self.textWidth, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var outcome: some View {
        let l = store.l10n
        switch page.status {
        case .waiting(let wait):
            VStack(alignment: .leading, spacing: 10) {
                Text(l.waitLabel(wait.kind))
                    .fontWeight(.semibold)
                    .foregroundStyle(.red)
                if !wait.prompt.isEmpty {
                    Text(wait.prompt)
                        .font(wait.kind == .permission ? Font.callout.monospaced() : Font.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
                Text(l.answerInTerminal)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(.red.opacity(0.08))
        case .ready(let outcome) where outcome.failed:
            VStack(alignment: .leading, spacing: 10) {
                Label(l.statusBadge(page.status), systemImage: "exclamationmark.triangle.fill")
                    .fontWeight(.semibold)
                    .foregroundStyle(.orange)
                if !outcome.summary.isEmpty { MarkdownMessageView(text: outcome.summary, l10n: l) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(.orange.opacity(0.1))
        case .ready(let outcome):
            if outcome.summary.isEmpty {
                Text(l.noSummary).foregroundStyle(.secondary)
            } else {
                MarkdownMessageView(text: outcome.summary, l10n: l)
            }
        case .working(let work):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l.running(work.currentTool))
            }
            if !page.lastWords.isEmpty { MarkdownMessageView(text: page.lastWords, l10n: l) }
        case .idle:
            if page.lastWords.isEmpty {
                Text(l.idleNote).foregroundStyle(.secondary)
            } else {
                MarkdownMessageView(text: page.lastWords, l10n: l)
            }
        }
    }

    @ViewBuilder
    private var changes: some View {
        let l = store.l10n
        if let diff = store.selectedDiff, diff.summary.hasChanges || diff.summary.incomplete {
            section(l.diffSummaryText(diff.summary)) {
                ForEach(ChangeNotice.all(diff, in: store.selectedFolder, isLate: store.selectedDiffIsLate, l10n: l)) { Notice(symbol: $0.symbol, text: $0.text) }
                if !diff.files.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(diff.files.prefix(Self.filesListed)) { file in
                            if file.id != diff.files.first?.id { Divider().padding(.leading, 40) }
                            CardRow { show(file.path) } label: { FileLine(file: file, l10n: l) }
                        }
                        if diff.files.count > Self.filesListed {
                            Divider().padding(.leading, 40)
                            CardRow { show(nil) } label: {
                                Text(l.moreFiles(diff.files.count - Self.filesListed))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 26)
                            }
                        }
                    }
                    .card()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        } else if !page.sharedFolderAgents.isEmpty && !page.status.isIdle {
            Notice(symbol: "person.2", text: l.sharedFolderNotice(page.sharedFolderAgents))
        }
    }

    private func show(_ file: String?) {
        store.selectedDiffFile = file
        store.activeTab = .diff
    }

    @ViewBuilder
    private var commits: some View {
        if let commits = store.selectedDiff?.commits, !commits.isEmpty {
            section(store.l10n.commitsTitle) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(commits) { commit in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(commit.sha.prefix(7))
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                            Text(commit.subject)
                                .lineLimit(2)
                        }
                        .textSelection(.enabled)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
            }
        }
    }

    @ViewBuilder
    private var steps: some View {
        let l = store.l10n, steps = page.steps
        if !steps.isEmpty {
            let isOpen = stepsOverride ?? page.status.isWorking
            VStack(alignment: .leading, spacing: 10) {
                Button { stepsOverride = !isOpen } label: {
                    HStack(spacing: 6) {
                        Text(l.stepsTitle(steps.count, failed: steps.filter(\.isError).count)).font(.headline)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? l.expanded : l.collapsed)
                if isOpen {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                        ForEach(steps) { step in
                            GridRow {
                                Text(step.tool)
                                    .foregroundStyle(step.isError ? .red : .secondary)
                                    .accessibilityLabel(step.isError ? "\(step.tool), \(l.stepFailed)" : step.tool)
                                Text(step.target)
                                    .monospaced()
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(step.durationMs.flatMap { $0 >= 1000 ? l.durationText(ms: $0) : nil } ?? "")
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                    .gridColumnAlignment(.trailing)
                            }
                        }
                    }
                    .font(.callout)
                    .padding(14)
                    .card()
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// "swift test · passed": green only when it is known to have passed.
private struct CheckLabel: View {
    let check: VerificationSignal
    let l10n: L10n

    var body: some View {
        Label(l10n.verificationLabel(check), systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .foregroundStyle(color)
    }

    private var symbol: String {
        switch check.status {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .ran: "circle"
        }
    }

    private var color: Color {
        switch check.status {
        case .passed: .green
        case .failed: .red
        case .ran: .secondary
        }
    }
}

/// A row of a card that opens something.
private struct CardRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                label.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(nsColor: .quaternarySystemFill).opacity(isHovered ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// How a file changed, its name with the folder after it, and by how much.
private struct FileLine: View {
    let file: DiffFile
    var showsFolder = true
    let l10n: L10n

    var body: some View {
        let path = file.path as NSString
        HStack(spacing: 10) {
            Text(file.isDeleted ? "D" : (file.isUntracked ? "A" : "M"))
                .font(.subheadline.weight(.semibold).monospaced())
                .foregroundStyle(file.isDeleted ? .red : (file.isUntracked ? .green : .orange))
                .frame(width: 16)
                .accessibilityLabel(l10n.fileState(file))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(path.lastPathComponent)
                    .layoutPriority(1)
                if showsFolder, !path.deletingLastPathComponent.isEmpty {
                    Text(path.deletingLastPathComponent)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .truncationMode(.head)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            if file.hadEarlierEdits {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .help(l10n.earlierEdits)
                    .accessibilityLabel(l10n.earlierEdits)
            }
            LineCounts(added: file.additions, removed: file.deletions)
        }
        .help(file.path)
    }
}

private struct Notice: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What to know before trusting the changes: whose they may be, and what could not be told.
private struct ChangeNotice: Identifiable {
    let symbol: String
    let text: String
    var id: String { text }

    static func all(_ diff: TurnDiff, in folder: String, isLate: Bool, l10n l: L10n) -> [ChangeNotice] {
        var out = diff.worktreeCollisions.map { ChangeNotice(symbol: "exclamationmark.triangle", text: l.worktreeCollisionNotice($0)) }
        let normFolder = SessionKey.normalizePath(folder)
        let normRoot = SessionKey.normalizePath(diff.repoRoot)
        let rootPrefix = normRoot.hasSuffix("/") ? normRoot : normRoot + "/"
        if !diff.files.isEmpty, !normFolder.isEmpty, normFolder != normRoot, !normFolder.hasPrefix(rootPrefix) {
            out.insert(ChangeNotice(symbol: "folder", text: l.changesElsewhereNotice((diff.repoRoot as NSString).abbreviatingWithTildeInPath)), at: 0)
        }
        if !diff.summary.sharedWith.isEmpty { out.append(ChangeNotice(symbol: "person.2", text: l.sharedChangesNotice(diff.summary.sharedWith))) }
        if isLate { out.append(ChangeNotice(symbol: "clock", text: l.lateChangesNotice)) }
        if diff.summary.incomplete { out.append(ChangeNotice(symbol: "questionmark.circle", text: l.incompleteChangesNotice)) }
        if diff.files.contains(where: \.hadEarlierEdits) { out.append(ChangeNotice(symbol: "clock.arrow.circlepath", text: l.earlierEditsNotice)) }
        else if diff.summary.mayHoldEarlier { out.append(ChangeNotice(symbol: "clock.arrow.circlepath", text: l.startNotSeenNotice)) }
        if diff.truncated { out.append(ChangeNotice(symbol: "scissors", text: l.truncatedChangesNotice)) }
        return out
    }
}

// MARK: - The Code

private struct ChangesView: View {
    @Bindable var store: AppStore

    var body: some View {
        let l = store.l10n
        switch store.changesState {
        case .measured(let diff) where !diff.files.isEmpty: code(diff)
        case .measured(let diff): message(diff.summary.incomplete ? l.incompleteChangesNotice : (diff.summary.hasChanges ? l.onlyEmptyCommits : l.noChanges))
        case .reading: message(l.readingChanges, busy: true)
        case .noFinishedTurn(let working): message(working ? l.turnStillRunning : l.nothingToReview)
        case .notMeasured(let canReadNow): message(l.changesNotRecorded, canReadNow: canReadNow)
        case .startUnknown: message(l.changesStartUnknown)
        case .unreadable: message(l.changesUnreadable)
        case .textNotKept: message(l.changesTextNotKept)
        }
    }

    private func message(_ text: String, busy: Bool = false, canReadNow: Bool = false) -> some View {
        VStack(spacing: 12) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "plusminus")
                    .font(.largeTitle)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if canReadNow {
                Button(store.l10n.readChangesNow) { store.readChangesNow() }
                    .padding(.top, 4)
                Text(store.l10n.readChangesNowHint)
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func code(_ diff: TurnDiff) -> some View {
        let notices = ChangeNotice.all(diff, in: store.selectedFolder, isLate: store.selectedDiffIsLate, l10n: store.l10n)
        return GeometryReader { geo in
            // In narrow windows (e.g. 880pt with sidebar open), collapse the 220pt file list into a top menu
            // so the code column keeps readable width instead of being squeezed to ~350pt.
            let showSidebarFiles = diff.files.count > 1 && geo.size.width >= 660
            let showTopBar = !showSidebarFiles && (diff.files.count > 1 || store.diffHunkTotal > 1)
            VStack(spacing: 0) {
                if !notices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) { ForEach(notices) { Notice(symbol: $0.symbol, text: $0.text) } }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
                if showTopBar {
                    diffTopBar(diff, showFilePicker: diff.files.count > 1 && !showSidebarFiles)
                    Divider()
                }
                HStack(spacing: 0) {
                    if showSidebarFiles {
                        VStack(spacing: 0) {
                            files(diff)
                            if store.diffHunkTotal > 1 {
                                HStack { Spacer(); hunkButtons }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                            }
                        }
                        .frame(width: 220)
                        Divider()
                    }
                    NativeDiffView(
                        patch: diff.unifiedPatch,
                        selectedFile: store.selectedDiffFile,
                        hunkNonce: store.diffHunkNonce,
                        hunkDelta: store.diffHunkDelta,
                        onHunkCount: { store.diffHunkTotal = $0 },
                        onOpenLine: { store.openDiffFileInEditor($0, line: $1) }
                    )
                }
            }
        }
    }

    private var hunkButtons: some View {
        let l = store.l10n
        return HStack(spacing: 2) {
            Button(l.prevHunkHelp, systemImage: "chevron.up") { store.jumpDiffHunk(delta: -1) }
                .help(l.prevHunkHelp)
            Button(l.nextHunkHelp, systemImage: "chevron.down") { store.jumpDiffHunk(delta: 1) }
                .help(l.nextHunkHelp)
        }
        .buttonStyle(QuietButtonStyle(size: 24))
    }

    private func diffTopBar(_ diff: TurnDiff, showFilePicker: Bool) -> some View {
        let l = store.l10n
        return HStack(spacing: 8) {
            if showFilePicker {
                Menu {
                    Button(l.allFiles(diff.files.count)) { store.selectedDiffFile = nil }
                    Divider()
                    ForEach(diff.files) { file in
                        Button("\(file.path) (+\(file.additions) −\(file.deletions))") {
                            store.selectedDiffFile = file.path
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(.secondary)
                        Text(store.selectedDiffFile ?? l.allFiles(diff.files.count))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
            } else if let only = diff.files.first {
                Text(only.path)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if store.diffHunkTotal > 1 { hunkButtons }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }

    private func files(_ diff: TurnDiff) -> some View {
        let l = store.l10n
        // Two files of one name are told apart by their folders.
        let shared = Set(Dictionary(grouping: diff.files) { ($0.path as NSString).lastPathComponent }.filter { $0.value.count > 1 }.keys)
        // An empty path stands for all of them: a list cannot select nothing on purpose.
        return List(selection: Binding(
            get: { store.selectedDiffFile ?? "" },
            set: { store.selectedDiffFile = $0?.isEmpty == false ? $0 : nil }
        )) {
            HStack {
                Text(l.allFiles(diff.files.count)).fontWeight(.medium)
                Spacer(minLength: 6)
                LineCounts(added: diff.summary.additions, removed: diff.summary.deletions)
            }
            .padding(.vertical, 3)
            .listRowSeparator(.hidden)
            .tag("")
            ForEach(diff.files) { file in
                FileLine(file: file, showsFolder: shared.contains((file.path as NSString).lastPathComponent), l10n: l)
                    .padding(.vertical, 3)
                    .listRowSeparator(.hidden)
                    .tag(file.path)
                    .contextMenu { if !file.isDeleted { Button(l.openInEditor) { store.openDiffFileInEditor(file.path) } } }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }
}
