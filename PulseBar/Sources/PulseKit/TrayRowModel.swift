import Foundation

/// One session row as a pure value (`TrayRowFace` draws it).
///
/// The title is the job — the task's own words, else the project, else the
/// agent — never a state word: the icon's lamp badge says the state. The
/// place (agent · project · branch) and what it said last come under it.
///
/// A row that wants the person is a **card**: every wait, and the first
/// result (`expanded`). A card shows the ask or the outcome whole, what the
/// turn did, and its buttons. Every other row is two lines.
package struct TrayRowModel: Equatable {
    package enum Action: Equatable {
        case focusTerminal
        /// Copy the command that attaches a terminal to a background session.
        case copyAttach
        /// Show all of what it said, or fold it again.
        case toggleWords
        /// Open what the turn changed.
        case showChanges
        /// Ignore a wait; a result was looked at.
        case dismiss
        case copy
    }

    /// What the row says under its place.
    package enum Summary: Equatable {
        /// The agent's words, a step, a state.
        case words(String)
        /// Machine text: the command or question a wait is about.
        case ask(String)
        /// What a failed turn ended on.
        case error(String)

        package var text: String {
            switch self {
            case .words(let text), .ask(let text), .error(let text): return text
            }
        }
    }

    /// The agent's own plan, as a bar.
    package struct Progress: Equatable {
        package var done: Int
        package var total: Int
        package var fraction: Double { total > 0 ? min(1, max(0, Double(done) / Double(total))) : 0 }
    }

    package var key: SessionKey
    package var agent: AgentID
    package var lamp: Lamp
    package var title: String
    /// "Claude · Pulse · fix-login"; what the title already says is left out.
    package var place: String
    /// A two-line row's second line: the project, then the summary. The
    /// icon already says the agent.
    package var detail: String
    package var summary: Summary?
    /// "12m · 3 files changed · 2 calls refused"; nil when none is known.
    package var facts: String?
    /// Another agent at the same files or in the same folder; nil none.
    package var caution: String?
    /// There is something to see in the changes window.
    package var canShowChanges: Bool
    /// The ask is a tool call, drawn as machine text; a question is prose.
    package var askIsCode: Bool
    package var progress: Progress?
    /// How long it has waited or run; how long ago it finished or was heard.
    package var ageText: String
    package var isCard: Bool
    package var isBlocked: Bool
    package var isYourTurn: Bool
    package var isQuiet: Bool
    package var canFocus: Bool
    /// The attach command of a background session; nil for any other.
    package var attachCommand: String?
    /// The words are longer than a card shows closed; nil when they fit.
    package var wordsOpen: Bool?
    /// Said briefly after a click that did not land on the exact tab.
    package var actionNotice: RowNotice?
    package var accessibilityLabel: String

    /// Something for the person to look at: its title is heavier.
    package var isUnread: Bool { isBlocked || isYourTurn }

    package static func truncate(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)) + "…"
    }

    package struct Input {
        package var row: AgentRow
        package var facts: SessionFacts
        /// What Git says the finished turn changed; nil not read.
        package var changes: TurnChanges?
        /// Agents at work in the same folder right now.
        package var together: [AgentID]
        package var actionNotice: RowNotice?
        package var showBranch: Bool
        /// The first result: drawn as a card.
        package var expanded: Bool
        /// The person asked for all of its words.
        package var wordsOpen: Bool
        package var lang: ResolvedLanguage
        package var nowMs: Int64

        package init(
            row: AgentRow,
            facts: SessionFacts = SessionFacts(),
            changes: TurnChanges? = nil,
            together: [AgentID] = [],
            actionNotice: RowNotice? = nil,
            showBranch: Bool = false,
            expanded: Bool = false,
            wordsOpen: Bool = false,
            lang: ResolvedLanguage,
            nowMs: Int64
        ) {
            self.row = row
            self.facts = facts
            self.changes = changes
            self.together = together
            self.actionNotice = actionNotice
            self.showBranch = showBranch
            self.expanded = expanded
            self.wordsOpen = wordsOpen
            self.lang = lang
            self.nowMs = nowMs
        }
    }

    package static func make(_ input: Input) -> TrayRowModel {
        let row = input.row, facts = input.facts, lang = input.lang
        let title = row.usefulTask.map { truncate($0, 80) } ?? (row.project.isEmpty ? row.agent.displayName : row.project)
        let background = row.isBackground ? L10n.t(.placeBackground, lang) : ""
        let place = [row.agent.displayName, row.project, input.showBranch ? row.branch : "", background]
            .filter { !$0.isEmpty && $0 != title }
            .joined(separator: " · ")
        let spot = [row.project, input.showBranch ? row.branch : "", background].filter { !$0.isEmpty && $0 != title }
        let isCard = row.isBlocked || (row.isYourTurn && input.expanded)

        var summary = Self.summary(row: row, facts: facts, limit: isCard ? 600 : 110, lang: lang)
        // A card says all it was told: folded to its start and its end, or
        // whole when the person asks.
        var wordsOpen: Bool?
        if isCard, row.isYourTurn, !row.isFailedTurn, !facts.lastWords.isEmpty {
            let whole = TurnWords.plain(facts.lastWords)
            let folded = TurnWords.folded(whole)
            if folded != nil { wordsOpen = input.wordsOpen }
            summary = .words(input.wordsOpen ? whole : folded ?? whole)
        }
        if summary?.text == title { summary = nil }
        let outcome = row.isYourTurn ? turnFacts(row: row, facts: facts, changes: input.changes, lang: lang) : ""
        let caution = row.isYourTurn
            ? input.changes?.caution(lang: lang)
            : input.together.isEmpty ? nil : String(format: L10n.t(.cautionTogether, lang), TurnChanges.names(input.together, lang))
        let progress = row.isRunning ? facts.turnPlan.map { Progress(done: $0.done, total: $0.total) } : nil
        let age = rowAge(row: row, facts: facts, nowMs: input.nowMs, lang: lang)
        let state = L10n.t(row.lamp.accessibilityKey, lang)
        let spoken = [state, title, place, summary?.text ?? "", outcome, caution ?? "", age]
        var said: [String] = []
        for part in spoken where !part.isEmpty && !said.contains(part) { said.append(part) }

        return TrayRowModel(
            key: row.key,
            agent: row.agent,
            lamp: row.lamp,
            title: title,
            place: place,
            detail: (spot + [summary?.text ?? ""]).filter { !$0.isEmpty }.joined(separator: " · "),
            summary: summary,
            facts: outcome.isEmpty ? nil : outcome,
            caution: caution,
            canShowChanges: canShowChanges(row: row, facts: facts, changes: input.changes),
            askIsCode: row.wait?.kind == .permission,
            progress: progress,
            ageText: age,
            isCard: isCard,
            isBlocked: row.isBlocked,
            isYourTurn: row.isYourTurn,
            isQuiet: row.isQuiet,
            canFocus: row.canFocusTerminal,
            attachCommand: row.isBackground ? row.attachCommand : nil,
            wordsOpen: wordsOpen,
            actionNotice: input.actionNotice,
            accessibilityLabel: said.joined(separator: ", ")
        )
    }

    private static func summary(row: AgentRow, facts: SessionFacts, limit: Int, lang: ResolvedLanguage) -> Summary? {
        func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }
        switch row.status {
        case .needsYou(let block):
            let ask = block.ask.trimmingCharacters(in: .whitespacesAndNewlines)
            return ask.isEmpty ? .words(L10n.waitKind(block.kind, lang)) : .ask(ask)
        case .yourTurn(_, let failed):
            if failed {
                guard !facts.lastError.isEmpty else { return .error(t(.failedTurn)) }
                return .error(truncate(String(format: t(.failedTurnLine), facts.lastError), limit))
            }
            return .words(facts.lastWords.isEmpty ? t(.yourTurn) : truncate(TurnWords.opening(facts.lastWords), limit))
        case .running(let stalled):
            if let plan = facts.turnPlan { return .words(truncate(planLine(plan, lang: lang), limit)) }
            if let step = stepLine(facts) { return .words(step) }
            return stalled ? .words(t(.stalledQuiet)) : nil
        case .processOnly:
            return .words(t(.processOnlyN))
        case .recent(.dismissedWait):
            return .words(t(.recentDismissed))
        case .recent(.silent), .recent(.quiet):
            return .words(stepLine(facts) ?? t(.stalledQuiet))
        case .recent(.atPrompt), .recent(.ended):
            return facts.lastWords.isEmpty ? nil : .words(truncate(TurnWords.opening(facts.lastWords), limit))
        }
    }

    /// "Step 4 of 7 · Write the tests" — the item being done, counted from
    /// one; all done reads as the last.
    package static func planLine(_ plan: SessionBook.PlanProgress, lang: ResolvedLanguage) -> String {
        let at = min(plan.total, plan.done + 1)
        let line = String(format: L10n.t(.planLine, lang), at, plan.total)
        return plan.now.isEmpty ? line : line + " · " + plan.now
    }

    /// Whether a result has changes to open: Git found some, or was not
    /// asked (the turn ended before Pulse was running) in a repository.
    package static func canShowChanges(row: AgentRow, facts: SessionFacts, changes: TurnChanges?) -> Bool {
        guard row.isYourTurn, facts.turnStartMs > 0 else { return false }
        return changes.map { !$0.files.isEmpty } ?? !row.branch.isEmpty
    }

    /// What the finished turn did: the files as Git tells them, else as far
    /// as its own events said.
    package static func turnFacts(
        row: AgentRow, facts: SessionFacts, changes: TurnChanges? = nil, lang: ResolvedLanguage
    ) -> String {
        func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }
        var bits: [String] = []
        if let since = row.turnSinceMs, facts.turnStartMs > 0, since - facts.turnStartMs >= 60_000 {
            bits.append(String(format: t(.factTook), L10n.duration(Double(since - facts.turnStartMs) / 1000, lang)))
        }
        let reported = facts.turnFiles.count
        let measured = changes?.said(reported: reported, lang: lang) ?? []
        bits += measured
        if measured.isEmpty, reported > 0 { bits.append(TurnChanges.count(reported, lang)) }
        if facts.turnDenied > 0 {
            bits.append(String(format: t(facts.turnDenied == 1 ? .factDenied1 : .factDenied), facts.turnDenied))
        }
        if facts.background { bits.append(t(.factBackground)) }
        return bits.joined(separator: " · ")
    }

    private static func stepLine(_ facts: SessionFacts) -> String? {
        guard let step = facts.runningSteps.last ?? facts.lastStep else { return nil }
        return truncate(step.target.isEmpty ? step.tool : "\(step.tool) · \(step.target)", 88)
    }

    private static func rowAge(row: AgentRow, facts: SessionFacts, nowMs: Int64, lang: ResolvedLanguage) -> String {
        if let since = row.wait?.sinceMs, since > 0 {
            return L10n.duration(max(0, Double(nowMs - since) / 1000.0), lang)
        }
        if let since = row.turnSinceMs, since > 0 {
            return L10n.ago(min(since, nowMs), nowMs: nowMs, lang)
        }
        if facts.turnStartMs > 0, row.isRunning {
            return L10n.duration(max(0, Double(nowMs - facts.turnStartMs) / 1000.0), lang)
        }
        // A quiet row says when it was last heard from.
        if row.isRecent, facts.lastEventMs > 0 {
            return L10n.ago(min(facts.lastEventMs, nowMs), nowMs: nowMs, lang)
        }
        return ""
    }

    /// Show Git branches only when multiple sessions share a repo on different branches.
    package static func multiBranchProjects(in rows: [AgentRow]) -> Set<String> {
        var branchesByProject: [String: Set<String>] = [:]
        for row in rows where !row.project.isEmpty && !row.branch.isEmpty {
            branchesByProject[row.project, default: []].insert(row.branch)
        }
        return Set(branchesByProject.compactMap { $0.value.count > 1 ? $0.key : nil })
    }
}

/// Brief transient notice shown on a row after a terminal-focus attempt could
/// not land on the exact tab. Pure.
package struct RowNotice: Equatable, Sendable {
    package var text: String
    package var automationLink: Bool
    /// It worked, and this says what to do next: not a warning.
    package var confirms: Bool

    package init(text: String, automationLink: Bool = false, confirms: Bool = false) {
        self.text = text
        self.confirms = confirms
        self.automationLink = automationLink
    }

    package static func appOnly(row: AgentRow, lang: ResolvedLanguage) -> RowNotice {
        let scripted = row.landingPlan.steps.contains { step in
            switch step {
            case .iTermSession, .ttyTab, .ghosttyTTY: return true
            default: return false
            }
        }
        return RowNotice(
            text: L10n.t(scripted ? .focusAppOnlyAutomation : .focusAppOnly, lang),
            automationLink: scripted
        )
    }
}
