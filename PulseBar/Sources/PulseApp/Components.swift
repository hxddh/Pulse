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

/// Where it works, and — once a turn is over — what it changed and how its tests went.
struct FactsLine: View {
    let agent: AgentID
    let project: String?
    let branch: String?
    var outcome: TurnOutcome?
    var lead: String?
    let l10n: L10n

    var body: some View {
        // Where there is no room for all of it, the branch goes first, then the numbers; never half a word of each.
        ViewThatFits(in: .horizontal) {
            line(branch: branch, counts: true)
            line(branch: nil, counts: true)
            line(branch: nil, counts: false)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func line(branch: String?, counts: Bool) -> some View {
        HStack(spacing: 5) {
            if let lead {
                Text(lead)
                    .fontWeight(.medium)
                    .foregroundStyle(.red)
                Text("·").accessibilityHidden(true)
            }
            Text([project ?? agent.displayName, branch].compactMap(\.self).joined(separator: " · "))
            Spacer(minLength: 6)
            if let check = outcome?.verification, check.status == .failed {
                Text(l10n.verificationLabel(check))
                    .foregroundStyle(.red)
                    .truncationMode(.middle)
                    .layoutPriority(1)
            }
            if counts, let diff = outcome?.diffSummary, let doubt = l10n.diffDoubt(diff) {
                Image(systemName: diff.incomplete ? "questionmark.circle" : "clock.arrow.circlepath")
                    .font(.caption)
                    .help(doubt)
                    .accessibilityLabel(doubt)
            }
            if counts, let diff = outcome?.diffSummary, diff.hasChanges {
                LineCounts(added: diff.additions, removed: diff.deletions)
                    .layoutPriority(2)
                    .accessibilityElement()
                    .accessibilityLabel(l10n.diffSummaryText(diff))
            }
        }
    }
}

/// "+10 −1", in the colors of the lines themselves.
struct LineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 4) {
            if added > 0 { Text("+\(added)").foregroundStyle(.green) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(.red) }
        }
        .font(.subheadline.monospacedDigit())
        .fixedSize()
    }
}

/// Whose session it is, and in the corner how it stands: one mark for both, wherever sessions are listed.
struct AgentTile: View {
    let agent: AgentID
    var status: SessionStatus?
    var size: CGFloat = 30
    let l10n: L10n

    private var badge: CGFloat { size * 0.42 }
    private var showsBadge: Bool { status.map { !$0.isIdle } ?? false }

    var body: some View {
        agentIconView(agent, size: size * 0.54)
            .foregroundStyle(status?.isIdle == false ? .primary : .secondary)
            .frame(width: size, height: size)
            .background(Color(nsColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .mask {
                // The badge stands clear of the tile, on whatever is behind them.
                Rectangle()
                    .overlay(alignment: .bottomTrailing) {
                        if showsBadge {
                            Circle()
                                .frame(width: badge + 4, height: badge + 4)
                                .offset(x: badge * 0.25 + 2, y: badge * 0.25 + 2)
                                .blendMode(.destinationOut)
                        }
                    }
                    .compositingGroup()
            }
            .overlay(alignment: .bottomTrailing) {
                if let status, showsBadge {
                    StatusBadge(status: status, size: badge)
                        .offset(x: badge * 0.25, y: badge * 0.25)
                }
            }
            .accessibilityElement()
            .accessibilityLabel([agent.displayName, status.map(l10n.statusBadge)].compactMap(\.self).joined(separator: ", "))
    }
}

/// The menu bar's mark for a state: a full disc waits for the person, a ring is at work.
struct StatusBadge: View {
    let status: SessionStatus
    let size: CGFloat

    var body: some View {
        switch status {
        case .waiting: Circle().fill(.red).frame(width: size, height: size)
        case .ready(let outcome):
            let hasIssue = outcome.failed || outcome.verification?.status == .failed
            symbol(hasIssue ? "exclamationmark.circle.fill" : "checkmark.circle.fill", hasIssue ? .orange : .blue)
        case .working: Circle().strokeBorder(.green, lineWidth: size * 0.2).frame(width: size, height: size)
        case .idle: EmptyView()
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .resizable()
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
            .frame(width: size, height: size)
    }
}

/// A symbol that shows its button only under the pointer, as in a system toolbar.
struct QuietButtonStyle: ButtonStyle {
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        QuietButton(configuration: configuration, size: size)
    }

    private struct QuietButton: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: size, height: size)
                .background(Color(nsColor: configuration.isPressed ? .secondarySystemFill : .tertiarySystemFill)
                    .opacity(isHovered ? 1 : 0), in: Circle())
                .contentShape(Circle())
                .onHover { isHovered = $0 }
        }
    }
}

extension View {
    /// A group of its own on the page, as in System Settings.
    func card(_ tint: Color = Color(nsColor: .quaternarySystemFill)) -> some View {
        background(tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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

/// A short message about what just happened, with undo where there is one. It floats over the page.
struct Toast: View {
    let store: AppStore
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.callout)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if store.toastAllowsUndo && store.canUndo {
                Button(store.l10n.undoAction) { store.undoLastAction() }
                    .buttonStyle(.borderless)
                    .fontWeight(.medium)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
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
