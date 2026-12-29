import AppKit
import PulseKit
import SwiftUI

// Pieces the popover and the review window share.

/// How long ago, kept current while it is on screen.
struct TimeAgo: View {
    let sinceMs: Int64
    let l10n: L10n

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(l10n.relativeTime(sinceMs: sinceMs, nowMs: Int64(context.date.timeIntervalSince1970 * 1000)))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }
}

/// The agent, where it works, and — once a turn is over — what it changed and how its tests went.
struct FactsLine: View {
    let agent: AgentID
    let project: String?
    let branch: String?
    var outcome: TurnOutcome?
    var lead: String?
    let l10n: L10n

    var body: some View {
        HStack(spacing: 5) {
            agentIconView(agent, size: 11)
                .accessibilityLabel(agent.displayName)
            if let lead {
                Text(lead).foregroundStyle(.red)
                Text("·").accessibilityHidden(true)
            }
            Text([project ?? agent.displayName, branch].compactMap(\.self).joined(separator: " · "))
                .truncationMode(.middle)
            Spacer(minLength: 6)
            if let check = outcome?.verification, check.status == .failed {
                Label(l10n.verificationLabel(check), systemImage: "xmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.red)
                    .truncationMode(.middle)
                    .layoutPriority(1)
            }
            if let diff = outcome?.diffSummary, diff.hasChanges {
                Text(l10n.lineCounts(added: diff.additions, removed: diff.deletions))
                    .monospacedDigit()
                    .layoutPriority(2)
                    .accessibilityLabel(l10n.diffSummaryText(diff))
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

extension SessionStatus {
    var outcome: TurnOutcome? { if case .ready(let outcome) = self { outcome } else { nil } }
    var wait: WaitingPrompt? { if case .waiting(let wait) = self { wait } else { nil } }
}

/// What a session has to say in a line or two: its question, its conclusion, or what it is doing.
func headline(of record: SessionRecord) -> String? {
    let text: String = switch record.status {
    case .waiting(let wait): wait.prompt
    case .ready(let outcome): plainFirstLine(outcome.summary)
    case .working(let work):
        if let step = work.recentSteps.last {
            step.target.isEmpty ? step.tool : "\(step.tool) \(step.target)"
        } else {
            work.currentTool ?? ""
        }
    case .idle: plainFirstLine(record.lastWords)
    }
    return text.isEmpty || text == record.displayTitle ? nil : text
}

private func plainFirstLine(_ markdown: String) -> String {
    let line = TurnText.firstMeaningfulLine(markdown, maxChars: 160)
    return (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        .map { String($0.characters) } ?? line
}

/// A short message about what just happened, with undo where there is one.
struct ToastBar: View {
    let store: AppStore
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 0)
            if store.toastAllowsUndo && store.canUndo {
                Button(store.l10n.undoAction) { store.undoLastAction() }
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

package func agentIconView(_ agent: AgentID, size: CGFloat) -> some View {
    Group {
        if let image = PulseResources.agentIcon(for: agent) {
            Image(nsImage: image)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
        } else {
            Image(systemName: "terminal")
                .font(.system(size: size * 0.85))
        }
    }
    .frame(width: size, height: size)
}
