import Foundation

/// One session row as a pure value rendered directly inside the single flat
/// popover (`TrayRowFace`). No separate detail screen, no 40-row timeline, no
/// digest metadata, no conflict radar.
///
/// - **Blocked row with a live `PendingDecision`**: renders an inline decision
///   card showing the complete, untruncated command/request (with a red danger
///   warning when `dangerous` is true) plus Allow / Deny / Terminal buttons.
/// - **Blocked row without a live decision** (e.g. `AskUserQuestion`, Copilot,
///   Pi, or after fallback): shows the full ask text + Terminal / Ignore.
/// - **Running / Stalled / Done / Process-only row**: clean scannable row with
///   1-line task/status/result and one-click terminal focus.
package struct TrayRowModel: Equatable {
    package enum Action: Equatable {
        case allow
        case deny
        case focusTerminal
        case dismiss
        case copyAsk
    }

    package struct DecisionCard: Equatable {
        /// Non-nil when a live UDS channel is waiting for Allow/Deny.
        package var decisionID: String?
        package var tool: String
        /// Complete, untruncated command or question text.
        package var fullText: String
        package var dangerous: Bool
        /// Return allows it, and Allow is the prominent button.
        package var quickAllow: Bool = false
        package var canDecideInPlace: Bool { decisionID != nil }
    }

    package var key: SessionKey
    package var agent: AgentID
    package var lamp: Lamp
    package var project: String
    /// Non-empty when the working tree has a meaningful Git branch to distinguish
    /// parallel worktrees (`main`/`master` omitted unless multiple branches exist).
    package var branch: String?
    package var headline: String
    /// Secondary line for running/stalled/done/process-only rows; nil when empty.
    package var subtitle: String?
    package var subtitleIsError: Bool
    /// Wait age for blocked rows ("12s"), elapsed time for running/done.
    package var ageText: String
    package var canFocus: Bool
    package var isBlocked: Bool
    package var isYourTurn: Bool
    package var isProcessOnly: Bool
    package var isRecent: Bool
    /// Populated for every blocked row so the request is always readable inline.
    package var decision: DecisionCard?
    /// Transient feedback after a failed terminal-focus attempt.
    package var actionNotice: RowNotice?
    package var accessibilityLabel: String

    package static func truncate(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)) + "…"
    }

    package struct Input {
        package var row: AgentRow
        package var facts: SessionFacts = SessionFacts()
        package var decision: PendingDecision? = nil
        package var actionNotice: RowNotice? = nil
        package var showBranch: Bool = false
        package var lang: ResolvedLanguage
        package var nowMs: Int64

        package init(
            row: AgentRow,
            facts: SessionFacts = SessionFacts(),
            decision: PendingDecision? = nil,
            actionNotice: RowNotice? = nil,
            showBranch: Bool = false,
            lang: ResolvedLanguage,
            nowMs: Int64
        ) {
            self.row = row
            self.facts = facts
            self.decision = decision
            self.actionNotice = actionNotice
            self.showBranch = showBranch
            self.lang = lang
            self.nowMs = nowMs
        }
    }

    package static func make(_ input: Input) -> TrayRowModel {
        let row = input.row
        let facts = input.facts
        let lang = input.lang
        let nowMs = input.nowMs

        let project = row.project.isEmpty ? row.agent.displayName : row.project
        let branch: String? = input.showBranch && !row.branch.isEmpty ? row.branch : nil
        let headline = rowHeadline(row: row, facts: facts, project: project, lang: lang)

        var decisionCard: DecisionCard?
        var subtitle: String?
        var subtitleIsError = false

        if row.isBlocked {
            let ask = (row.wait?.ask ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let live = input.decision {
                decisionCard = DecisionCard(
                    decisionID: live.id,
                    tool: live.tool,
                    fullText: live.fullText,
                    dangerous: live.dangerous,
                    quickAllow: live.quickAllow
                )
            } else {
                let kindLabel = row.wait.map { L10n.waitKind($0.kind, lang) } ?? L10n.t(.needsYou, lang)
                let text = ask.isEmpty ? kindLabel : ask
                let dangerous = DecisionSafety.isDangerous(text: text)
                decisionCard = DecisionCard(
                    decisionID: nil,
                    tool: "",
                    fullText: text,
                    dangerous: dangerous
                )
            }
        } else if row.isYourTurn {
            if facts.failedTurn, !facts.lastError.isEmpty {
                subtitle = truncate(String(format: L10n.t(.failedTurnLine, lang), facts.lastError), 110)
                subtitleIsError = true
            } else if !facts.lastWords.isEmpty {
                subtitle = truncate(facts.lastWords, 110)
            } else {
                subtitle = L10n.t(.yourTurn, lang)
            }
        } else if row.isStalled {
            subtitle = stepSubtitle(facts: facts, lang: lang) ?? L10n.t(.stalledQuiet, lang)
        } else if row.isRunning {
            subtitle = stepSubtitle(facts: facts, lang: lang)
        } else if row.isProcessOnly {
            subtitle = L10n.t(.processOnlyN, lang)
        } else if case .recent(let reason) = row.status {
            // What it last said, when it said something; else why it is
            // quiet.
            switch reason {
            case .dismissedWait:
                subtitle = row.usefulTask == nil ? nil : L10n.t(.recentDismissed, lang)
            case .silent, .quiet:
                subtitle = stepSubtitle(facts: facts, lang: lang)
            case .atPrompt, .ended:
                subtitle = facts.lastWords.isEmpty ? nil : truncate(facts.lastWords, 110)
            }
        }

        // One fact once: a second line that says what the first does goes.
        if subtitle == headline { subtitle = nil }
        let ageText = rowAge(row: row, facts: facts, nowMs: nowMs, lang: lang)
        let a11y = [row.agent.displayName, project, headline, subtitle ?? decisionCard?.fullText ?? "", ageText]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        return TrayRowModel(
            key: row.key,
            agent: row.agent,
            lamp: row.lamp,
            project: project,
            branch: branch,
            headline: headline,
            subtitle: subtitle,
            subtitleIsError: subtitleIsError,
            ageText: ageText,
            canFocus: row.canFocusTerminal,
            isBlocked: row.isBlocked,
            isYourTurn: row.isYourTurn,
            isProcessOnly: row.isProcessOnly,
            isRecent: row.isRecent,
            decision: decisionCard,
            actionNotice: input.actionNotice,
            accessibilityLabel: a11y
        )
    }

    private static func rowHeadline(row: AgentRow, facts: SessionFacts, project: String, lang: ResolvedLanguage) -> String {
        if let task = row.usefulTask {
            return truncate(task, 56)
        }
        if row.isBlocked {
            return row.wait.map { L10n.waitKind($0.kind, lang) } ?? L10n.t(.needsYou, lang)
        }
        // Its last words are the subtitle: never said twice.
        if row.isYourTurn {
            return L10n.t(.yourTurn, lang)
        }
        if case .recent(let reason) = row.status {
            switch reason {
            case .dismissedWait: return L10n.t(.recentDismissed, lang)
            case .silent, .quiet: return L10n.t(.stalledQuiet, lang)
            case .atPrompt, .ended: return L10n.t(.timelineAtPrompt, lang)
            }
        }
        return L10n.t(row.isProcessOnly ? .processOnly : .running, lang)
    }

    private static func stepSubtitle(facts: SessionFacts, lang: ResolvedLanguage) -> String? {
        if let live = facts.runningSteps.last {
            let label = live.target.isEmpty ? live.tool : "\(live.tool) · \(live.target)"
            return truncate(label, 88)
        }
        if let step = facts.lastStep {
            let label = step.target.isEmpty ? step.tool : "\(step.tool) · \(step.target)"
            return truncate(label, 88)
        }
        return nil
    }

    private static func rowAge(row: AgentRow, facts: SessionFacts, nowMs: Int64, lang: ResolvedLanguage) -> String {
        if let since = row.wait?.sinceMs, since > 0 {
            return L10n.duration(max(0, Double(nowMs - since) / 1000.0), lang)
        }
        if case .yourTurn(let since) = row.status, since > 0 {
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

    package init(text: String, automationLink: Bool = false) {
        self.text = text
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
