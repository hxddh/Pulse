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

    package var body: some View {
        let l = store.l10n
        NavigationSplitView {
            WorkbenchSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
        } detail: {
            // The window decides the size, never the page: without the zeros, a page taller than the window at its
            // narrowest is centered in it, and its title slides under the toolbar.
            detail
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .bottom) { toast }
        }
        .toolbar {
            ToolbarItemGroup {
                if store.projection.readyCount > 1 {
                    Button(l.markAllSeen, systemImage: "checkmark.circle") { store.markAllSeen() }
                        .help(l.markAllSeen)
                }
                Toggle(l.groupByProjectLabel, systemImage: "folder", isOn: Binding(
                    get: { store.settings.groupByProject },
                    set: { on in store.updateSetting { $0.groupByProject = on } }
                ))
                .help(l.groupByProjectLabel)
                Toggle(l.pinPanel, systemImage: "pin", isOn: Binding(
                    get: { store.workbenchPinned },
                    set: { _ in store.toggleWorkbenchPinned() }
                ))
                .help(store.workbenchPinned ? l.unpinPanel : l.pinPanel)
                Button(l.settingsMenu, systemImage: "gearshape") { store.onOpenSettings?(nil) }
                    .help(l.settingsMenu)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let turn = store.selectedReviewed {
            TurnView(store: store, page: TurnPage(turn))
                .id(turn.id)
        } else if let item = store.selectedItem {
            TurnView(store: store, page: TurnPage(item))
                .id(item.record.key)
        } else {
            ContentUnavailableView(store.l10n.emptyTitle, systemImage: "tray", description: Text(store.l10n.emptySubtitle))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let text = store.toastMessage {
            ToastBar(store: store, text: text)
                .fixedSize()
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.separator))
                .padding(.bottom, 18)
        }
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
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDotBadge(status: record.status, l10n: store.l10n)
            VStack(alignment: .leading, spacing: 2) {
                rowTitle(record.displayTitle, ms: record.lastEventMs)
                FactsLine(agent: record.agent, project: record.projectName, branch: record.branch,
                          outcome: record.status.outcome, l10n: store.l10n)
            }
        }
        .padding(.vertical, 3)
        .contextMenu { SessionMenu(store: store, item: item) }
        .tag(AppStore.ListEntry.live(record.key))
        .id(AppStore.ListEntry.live(record.key))
    }

    private func reviewed(_ turn: ReviewedTurn) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            rowTitle(turn.title, ms: turn.outcome.endedAtMs)
            FactsLine(agent: turn.agent, project: turn.projectName, branch: turn.branch, outcome: turn.outcome, l10n: store.l10n)
        }
        .padding(.vertical, 3)
        .contextMenu { Button(store.l10n.restoreToInbox) { store.restoreReviewedTurn(turn) } }
        .tag(AppStore.ListEntry.reviewed(turn.id))
        .id(AppStore.ListEntry.reviewed(turn.id))
    }

    private func rowTitle(_ title: String, ms: Int64) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.body.weight(.medium))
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
    @State private var stepsShown = false

    /// Long lines are hard to read; the page keeps to this however wide the window.
    private static let textWidth: CGFloat = 700
    private static let filesListed = 8

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch store.activeTab {
            case .summary: brief
            case .diff: ChangesView(store: store)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        let l = store.l10n
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if page.reviewed == nil { StatusDotBadge(status: page.status, l10n: l) }
                    Text(page.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                facts
            }
            HStack(spacing: 8) {
                Picker(l.pageLabel, selection: $store.activeTab) {
                    Text(l.summaryTab).tag(DetailTab.summary)
                    Text(changesTitle).tag(DetailTab.diff)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                actions
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var facts: some View {
        let l = store.l10n, outcome = page.status.outcome
        return HStack(spacing: 6) {
            agentIconView(page.agent, size: 12).accessibilityHidden(true)
            Text([page.agent.displayName, page.project, page.branch, outcome?.durationMs.flatMap(l.durationText)].compactMap(\.self).joined(separator: " · "))
                .lineLimit(1)
                .truncationMode(.middle)
            if let outcome {
                if let check = outcome.verification {
                    Text("·").accessibilityHidden(true)
                    CheckLabel(check: check, l10n: l)
                }
            } else if case .working(let work) = page.status {
                Text("·").accessibilityHidden(true)
                TimeAgo(sinceMs: work.startedAtMs, l10n: l)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private var changesTitle: String {
        guard let summary = store.selectedDiff?.summary, summary.fileCount > 0 else { return store.l10n.diffTab }
        return "\(store.l10n.diffTab) \(summary.fileCount)"
    }

    @ViewBuilder
    private var actions: some View {
        let l = store.l10n
        Button(l.copyText, systemImage: "doc.on.doc") { store.copyText() }
            .labelStyle(.iconOnly)
            .help(l.copyText)
        if let turn = page.reviewed {
            Button(l.restoreToInbox) { store.restoreReviewedTurn(turn) }
        } else if let item = page.item {
            let terminal = item.landingPlan.canJump
                ? Button(item.landingPlan.attachCommand == nil ? l.goToTerminal : l.copyAttach) { store.jumpToSession(item) } : nil
            // The one that ends this page is the prominent one: answering a wait, or having seen a result.
            if page.status.isReady {
                terminal
                Button(l.markSeen) { store.dismissOrMarkSeen(item.record.key) }
                    .buttonStyle(.borderedProminent)
            } else {
                if page.status.isWaiting { Button(l.dismissWait) { store.dismissOrMarkSeen(item.record.key) } }
                terminal.buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: Brief: what it came to, what it changed, then how it got there

    private var brief: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 22) {
                outcome
                if let check = page.status.outcome?.verification, check.status == .failed, let excerpt = check.errorExcerpt, !excerpt.isEmpty {
                    section(store.l10n.failedCheckTitle(check.command)) {
                        Text(excerpt)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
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
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var outcome: some View {
        let l = store.l10n
        switch page.status {
        case .waiting(let wait):
            VStack(alignment: .leading, spacing: 8) {
                Text(l.waitLabel(wait.kind))
                    .font(.headline)
                    .foregroundStyle(.red)
                if !wait.prompt.isEmpty {
                    Text(wait.prompt)
                        .font(wait.kind == .permission ? Font.callout.monospaced() : Font.body)
                        .textSelection(.enabled)
                }
                Text(l.answerInTerminal)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .ready(let outcome):
            if outcome.failed { Label(l.statusBadge(page.status), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.headline) }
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
                ChangeNotices(store: store, diff: diff)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.files.prefix(Self.filesListed)) { file in
                        Button {
                            store.selectedDiffFile = file.path
                            store.activeTab = .diff
                        } label: {
                            FileLine(file: file, name: file.path, l10n: l)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if diff.files.count > Self.filesListed {
                        Button(l.moreFiles(diff.files.count - Self.filesListed)) {
                            store.selectedDiffFile = nil
                            store.activeTab = .diff
                        }
                        .buttonStyle(.link)
                        .padding(.vertical, 4)
                    }
                }
            }
        } else if !page.sharedFolderAgents.isEmpty && !page.status.isIdle {
            Notice(symbol: "person.2", text: l.sharedFolderNotice(page.sharedFolderAgents))
        }
    }

    @ViewBuilder
    private var commits: some View {
        if let commits = store.selectedDiff?.commits, !commits.isEmpty {
            section(store.l10n.commitsTitle) {
                ForEach(commits) { commit in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(commit.sha.prefix(7))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                        Text(commit.subject)
                            .lineLimit(2)
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private var steps: some View {
        let l = store.l10n, steps = page.steps
        if !steps.isEmpty {
            DisclosureGroup(isExpanded: Binding(get: { stepsShown || page.status.isWorking }, set: { stepsShown = $0 })) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    ForEach(steps) { step in
                        GridRow {
                            Text(step.tool)
                                .foregroundStyle(step.isError ? .red : .secondary)
                                .accessibilityLabel(step.isError ? "\(step.tool), \(l.stepFailed)" : step.tool)
                            Text(step.target)
                                .monospaced()
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(step.durationMs.flatMap { $0 >= 1000 ? l.durationText(ms: $0) : nil } ?? "")
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                                .gridColumnAlignment(.trailing)
                        }
                    }
                }
                .font(.callout)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(l.stepsTitle(steps.count, failed: steps.filter(\.isError).count))
                    .font(.headline)
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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

private struct FileLine: View {
    let file: DiffFile
    let name: String
    let l10n: L10n

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: file.isDeleted ? "minus.square" : (file.isUntracked ? "plus.square" : "square.and.pencil"))
                .foregroundStyle(file.isDeleted ? .red : (file.isUntracked ? .green : .secondary))
                .frame(width: 14)
                .accessibilityLabel(l10n.fileState(file))
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 6)
            if file.hadEarlierEdits {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .help(l10n.earlierEdits)
                    .accessibilityLabel(l10n.earlierEdits)
            }
            Text(l10n.lineCounts(added: file.additions, removed: file.deletions))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .font(.callout)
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
private struct ChangeNotices: View {
    let store: AppStore
    let diff: TurnDiff

    var body: some View {
        let l = store.l10n
        ForEach(diff.worktreeCollisions, id: \.self) { Notice(symbol: "exclamationmark.triangle", text: l.worktreeCollisionNotice($0)) }
        if !diff.summary.sharedWith.isEmpty { Notice(symbol: "person.2", text: l.sharedChangesNotice(diff.summary.sharedWith)) }
        if store.selectedDiffIsLate { Notice(symbol: "clock", text: l.lateChangesNotice) }
        if diff.summary.incomplete { Notice(symbol: "questionmark.circle", text: l.incompleteChangesNotice) }
        if diff.files.contains(where: \.hadEarlierEdits) { Notice(symbol: "clock.arrow.circlepath", text: l.earlierEditsNotice) }
        if diff.truncated { Notice(symbol: "scissors", text: l.truncatedChangesNotice) }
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
        VStack(spacing: 10) {
            if busy { ProgressView().controlSize(.small) }
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if canReadNow {
                Button(store.l10n.readChangesNow) { store.readChangesNow() }
                Text(store.l10n.readChangesNowHint)
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func code(_ diff: TurnDiff) -> some View {
        VStack(spacing: 0) {
            toolbar(diff)
            Divider()
            HStack(spacing: 0) {
                // One file needs no list of files.
                if diff.files.count > 1 {
                    files(diff)
                        .frame(width: 240)
                    Divider()
                }
                NativeDiffView(
                    patch: diff.unifiedPatch,
                    selectedFile: store.selectedDiffFile,
                    hunkNonce: store.diffHunkNonce,
                    hunkDelta: store.diffHunkDelta,
                    onHunkStateChange: { current, total in
                        store.diffHunkCurrent = current
                        store.diffHunkTotal = total
                    },
                    onOpenLine: { store.openDiffFileInEditor($0, line: $1) }
                )
            }
        }
    }

    private func toolbar(_ diff: TurnDiff) -> some View {
        let l = store.l10n
        let file = store.selectedDiffFile ?? (diff.files.count == 1 ? diff.files[0].path : nil)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(l.diffSummaryText(diff.summary))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let file, diff.files.first(where: { $0.path == file })?.isDeleted == false {
                    Button(l.openInEditor) { store.openDiffFileInEditor(file) }
                }
                Text(store.diffHunkCurrent > 0 ? "\(store.diffHunkCurrent) / \(store.diffHunkTotal)" : l.hunkCount(store.diffHunkTotal))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                ControlGroup {
                    Button(l.prevHunkHelp, systemImage: "chevron.up") { store.jumpDiffHunk(delta: -1) }
                        .help(l.prevHunkHelp)
                    Button(l.nextHunkHelp, systemImage: "chevron.down") { store.jumpDiffHunk(delta: 1) }
                        .help(l.nextHunkHelp)
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .disabled(store.diffHunkTotal == 0)
            }
            .controlSize(.small)
            ChangeNotices(store: store, diff: diff)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    private func files(_ diff: TurnDiff) -> some View {
        let l = store.l10n
        let names = Self.shortNames(diff.files.map(\.path))
        // An empty path stands for all of them: a list cannot select nothing on purpose.
        return List(selection: Binding(
            get: { store.selectedDiffFile ?? "" },
            set: { store.selectedDiffFile = $0?.isEmpty == false ? $0 : nil }
        )) {
            Text(l.allFiles(diff.files.count))
                .font(.callout)
                .tag("")
            ForEach(diff.files) { file in
                FileLine(file: file, name: names[file.path] ?? file.path, l10n: l)
                    .tag(file.path)
                    .contextMenu { if !file.isDeleted { Button(l.openInEditor) { store.openDiffFileInEditor(file.path) } } }
            }
        }
        .listStyle(.inset)
    }

    /// The file name, with its folder where two share it.
    static func shortNames(_ paths: [String]) -> [String: String] {
        let shared = Dictionary(grouping: paths) { ($0 as NSString).lastPathComponent }
        return Dictionary(paths.map { path in
            let name = (path as NSString).lastPathComponent
            return (path, shared[name]?.count == 1 ? name : path.split(separator: "/").suffix(2).joined(separator: "/"))
        }, uniquingKeysWith: { first, _ in first })
    }
}
